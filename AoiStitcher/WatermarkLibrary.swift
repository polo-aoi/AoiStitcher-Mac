import AppKit
import Combine
import Foundation
import ImageIO

nonisolated struct WatermarkLibraryItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var note: String
    var fileName: String
    var fileID: String?
    var revision: String?
    var folder: String { (fileName as NSString).deletingLastPathComponent }
    /// Used only to make migration from the former single-watermark file idempotent.
    var legacySourceIdentifier: String?

    init(id: UUID = UUID(), name: String, note: String = "", fileName: String,
         legacySourceIdentifier: String? = nil) {
        self.id = id
        self.name = name
        self.note = note
        self.fileName = fileName
        self.legacySourceIdentifier = legacySourceIdentifier
    }
}

@MainActor
final class WatermarkLibraryStore: ObservableObject {
    static let shared = WatermarkLibraryStore()
    @Published private(set) var directory: URL
    @Published var transferring = false
    func activate(_ root: URL) {
        generation &+= 1
        directory = root.appendingPathComponent("Watermarks", isDirectory: true)
        transferring = false
        reload()
    }
    @Published private(set) var items: [WatermarkLibraryItem] = []
    @Published private(set) var folders: [String] = []
    @Published private(set) var loadError: String?
    @Published private(set) var generation: Int = 0
    private let imageCache = NSCache<NSString, NSImage>()
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var failedImageIDs = Set<UUID>()
    private var failedThumbnailKeys = Set<String>()
    private var pendingReadError: String?
    private var refreshing = false
    private var canWrite = false
    private let defaults: UserDefaults
    private let legacySource: URL?
    private var observations = Set<AnyCancellable>()

    init(directoryURL: URL? = nil, defaults: UserDefaults = .standard,
         legacyDirectory: URL? = nil) {
        self.defaults = defaults
        self.directory = (directoryURL ?? WatermarkLocation.directory).standardizedFileURL
        self.legacySource = legacyDirectory ?? (directoryURL == nil ? WatermarkLocation.legacy : nil)
        imageCache.countLimit = 6
        imageCache.totalCostLimit = 160 * 1024 * 1024
        thumbnailCache.countLimit = 32
        thumbnailCache.totalCostLimit = 24 * 1024 * 1024
        guard AssetLocation.available(directory) else {
            fail(WatermarkLibraryError.fileOperation("请重新连接素材库。"))
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try WatermarkFolder.requireFolder(directory, create: true)
        } catch { fail(error); return }
        reload()
    }

    func observeChanges() {
        guard observations.isEmpty else { return }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshFromDisk() }.store(in: &observations)
        Timer.publish(every: 3, tolerance: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refreshFromDisk() }.store(in: &observations)
    }

    private func accept(_ snapshot: WatermarkFolder.Snapshot, force: Bool = false) {
        if force || !canWrite || items != snapshot.items || folders != snapshot.folders {
            generation &+= 1
            pendingReadError = nil
            failedImageIDs.removeAll()
            failedThumbnailKeys.removeAll()
            imageCache.removeAllObjects()
            thumbnailCache.removeAllObjects()
            canWrite = true
            if loadError != nil { loadError = nil }
            folders = snapshot.folders
            items = snapshot.items
        }
    }

    private func fail(_ error: Error) {
        canWrite = false
        let message = "无法同步水印库。\(error.localizedDescription)"
        if loadError != message { loadError = message }
    }

    func reload() {
        guard !transferring else { return }
        guard AssetLocation.available(directory) else { fail(WatermarkLibraryError.indexUnreadable); return }
        do {
            if let legacySource, !defaults.bool(forKey: WatermarkLocation.migratedKey) {
                try WatermarkFolder.requireFolder(directory, create: true)
                let hasLegacy = FileManager.default.fileExists(atPath: legacySource.appendingPathComponent("index.json").path)
                let result = try WatermarkFolder.prepare(directory, from: hasLegacy ? legacySource : nil, legacy: true)
                defaults.set(true, forKey: WatermarkLocation.migratedKey)
                accept(result, force: true)
            } else {
                accept(try WatermarkFolder.load(directory), force: true)
            }
        } catch { fail(error) }
    }

    /// Finder edits are reconciled off the main actor. Never overwrite an import,
    /// rename, or directory switch which finished while the scanner was running.
    func refreshFromDisk() {
        guard !transferring, AssetLocation.available(directory), !refreshing else { return }
        if let _ = legacySource, !defaults.bool(forKey: WatermarkLocation.migratedKey) { reload(); return }
        let root = directory, before = items, revision = generation
        refreshing = true
        Task {
            defer { refreshing = false }
            let result = await Task.detached(priority: .utility) {
                Result { try WatermarkFolder.scan(root, previous: before) }
            }.value
            guard !transferring, revision == generation, directory == root, AssetLocation.available(root) else { return }
            do {
                let current = try result.get()
                if !canWrite { reload(); return }
                if current.items != before { try WatermarkFolder.write(current.items, in: root) }
                accept(current)
            } catch { fail(error) }
        }
    }

    private func checkWritable() throws {
        guard !transferring, AssetLocation.available(directory), canWrite else { throw WatermarkLibraryError.indexUnreadable }
        try WatermarkFolder.requireFolder(directory)
    }

    func imageURL(for item: WatermarkLibraryItem) -> URL {
        directory.appendingPathComponent(item.fileName)
    }

    private func verified(_ row: WatermarkLibraryItem) throws -> URL {
        guard AssetLocation.available(directory) else { throw WatermarkLibraryError.indexUnreadable }
        _ = try WatermarkFolder.folder(row.folder, in: directory)
        let file = imageURL(for: row)
        guard let attrs = WatermarkFolder.attributes(file), attrs.id == row.fileID, attrs.revision == row.revision
        else { throw WatermarkLibraryError.itemNotFound }
        return file
    }

    func item(legacySourceIdentifier: String) -> WatermarkLibraryItem? {
        items.first { $0.legacySourceIdentifier == legacySourceIdentifier }
    }

    func item(id: UUID?) -> WatermarkLibraryItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    func image(for id: UUID?) -> NSImage? {
        guard let item = item(id: id) else { return nil }
        let key = item.id.uuidString as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        guard !failedImageIDs.contains(item.id) else { return nil }
        guard let url = try? verified(item) else { refreshFromDisk(); return nil }
        guard let image = NSImage(contentsOf: url),
              let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            failedImageIDs.insert(item.id)
            reportReadError("无法读取水印“\(item.name)”的图片文件。")
            return nil
        }
        let byteCost = Int64(pixels.width) * Int64(pixels.height) * 4
        imageCache.setObject(image, forKey: key, cost: Int(min(byteCost, Int64(Int.max))))
        return image
    }

    func thumbnail(for id: UUID?, maximumDimension: CGFloat = 240) -> NSImage? {
        guard let item = item(id: id) else { return nil }
        let limit = max(1, min(maximumDimension.isFinite ? maximumDimension : 240, 2048))
        let key = "\(item.id.uuidString)-\(Int(limit))" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard !failedThumbnailKeys.contains(key as String) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(limit),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let file = try? verified(item), let source = CGImageSourceCreateWithURL(file as CFURL,
                                                     [kCGImageSourceShouldCache: false] as CFDictionary),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            failedThumbnailKeys.insert(key as String)
            reportReadError("无法读取水印“\(item.name)”的缩略图。")
            return nil
        }
        let thumbnail = NSImage(cgImage: pixels,
                                size: NSSize(width: pixels.width, height: pixels.height))
        thumbnailCache.setObject(thumbnail, forKey: key,
                                 cost: pixels.width * pixels.height * 4)
        return thumbnail
    }

    @discardableResult
    func importImage(from url: URL, name: String, note: String, into folder: String = "",
                     legacySourceIdentifier: String? = nil) throws -> WatermarkLibraryItem {
        try checkWritable()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let parent = try WatermarkFolder.folder(folder, in: directory)
        let original = url.standardizedFileURL
        if let existing = items.first(where: { imageURL(for: $0).standardizedFileURL.path == original.path }) {
            _ = try verified(existing)
            return existing
        }
        let stem = WatermarkFolder.cleanName(name.isEmpty ? original.deletingPathExtension().lastPathComponent : name,
                                             fallback: "水印")
        let file = try WatermarkFolder.copy(original, into: parent, stem: stem)
        let path = folder.isEmpty ? file.lastPathComponent : folder + "/" + file.lastPathComponent
        guard let attrs = WatermarkFolder.attributes(file) else { throw WatermarkLibraryError.itemNotFound }
        var next = items
        if let index = next.firstIndex(where: { $0.fileName == path }) {
            if let legacySourceIdentifier { next[index].legacySourceIdentifier = legacySourceIdentifier }
            next[index].fileID = attrs.id
            next[index].revision = attrs.revision
        } else {
            var row = WatermarkLibraryItem(name: file.deletingPathExtension().lastPathComponent, note: note,
                                           fileName: path, legacySourceIdentifier: legacySourceIdentifier)
            row.fileID = attrs.id
            row.revision = attrs.revision
            next.append(row)
        }
        try WatermarkFolder.write(next, in: directory)
        accept(.init(items: next, folders: folders))
        guard let row = itemByPath(path) else { throw WatermarkLibraryError.itemNotFound }
        return row
    }

    private func itemByPath(_ path: String) -> WatermarkLibraryItem? {
        items.first { $0.fileName == path }
    }

    @discardableResult
    func importLegacyImage(from url: URL, name: String, note: String,
                           legacySourceIdentifier: String) throws -> WatermarkLibraryItem {
        if let existing = item(legacySourceIdentifier: legacySourceIdentifier) { return existing }
        return try importImage(from: url, name: name, note: note, legacySourceIdentifier: legacySourceIdentifier)
    }

    func update(id: UUID, name: String, note: String) throws {
        try checkWritable()
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw WatermarkLibraryError.itemNotFound }
        var rows = items
        let item = rows[index]
        let source = try verified(item)
        let newName = WatermarkFolder.cleanName(name, fallback: item.name)
        let target = source.deletingLastPathComponent().appendingPathComponent(newName + "." + source.pathExtension)
        let change = newName != item.name
        if change {
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw WatermarkLibraryError.fileOperation("该文件夹已有同名水印，请换个名字。")
            }
            try FileManager.default.moveItem(at: source, to: target)
        }
        do {
            if change {
                rows[index].name = newName
                rows[index].fileName = item.folder.isEmpty ? target.lastPathComponent : item.folder + "/" + target.lastPathComponent
                rows[index].revision = WatermarkFolder.attributes(target)?.revision
            }
            rows[index].note = note
            try WatermarkFolder.write(rows, in: directory)
            accept(.init(items: rows, folders: folders))
        } catch {
            if change { try? FileManager.default.moveItem(at: target, to: source) }
            throw error
        }
    }

    func remove(id: UUID) throws {
        try checkWritable()
        guard let item = item(id: id) else { throw WatermarkLibraryError.itemNotFound }
        let file = try verified(item)
        // No permanent-delete fallback, including on external disks without Trash.
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        let rows = items.filter { $0.id != id }
        accept(.init(items: rows, folders: folders))
        do { try WatermarkFolder.write(rows, in: directory) }
        catch { fail(error) }
    }

    private func reportReadError(_ message: String) {
        guard loadError != message, pendingReadError != message else { return }
        pendingReadError = message
        // Image requests can originate in a SwiftUI body; publish on the next turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingReadError == message else { return }
            self.pendingReadError = nil
            self.loadError = message
        }
    }

}

nonisolated enum WatermarkLibraryError: LocalizedError {
    case busy
    case indexUnreadable
    case invalidIndex
    case unsupportedIndexVersion
    case itemNotFound
    case invalidImage(String)
    case fileOperation(String)

    var errorDescription: String? {
        switch self {
        case .busy: return "水印库正在处理其他任务，请稍后再试。"
        case .indexUnreadable:
            return "水印库索引无法读取，为保护已有素材，暂时不能修改水印库。"
        case .invalidIndex:
            return "水印库索引包含无效文件名，为避免访问库外文件，当前水印库只读。"
        case .unsupportedIndexVersion:
            return "水印库格式版本不受支持。"
        case .itemNotFound:
            return "找不到要操作的水印素材。"
        case .invalidImage(let name):
            return "无法读取图片“\(name)”，请选择有效的水印图片。"
        case .fileOperation(let reason):
            return "水印库保存失败：\(reason)"
        }
    }
}
