import AppKit
import Combine
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// Launch Services can return a dynamic type for an otherwise valid image.
/// This is a candidate filter. ImageIO still validates the actual contents.
nonisolated enum LibraryImageFile {
    private static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "jpe", "heic", "heif", "tiff", "tif", "webp",
        "gif", "bmp", "avif", "jp2", "psd", "ico", "dng"
    ]
    static func accepts(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased()) ||
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }
}

/// The preview and normal app have separate, stable roots across upgrades.
/// Previous user selections are consulted only by the one-time importer.
nonisolated enum LibraryEnvironment {
    static let isPreview = Bundle.main.bundleIdentifier == "polo-aoi.AoiStitcher.Preview"
    private static let name = isPreview ? "AoiStitcher Preview" : "AoiStitcher"
    private static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    static let libraryParent = support.appendingPathComponent(name, isDirectory: true)
    static let previewCache = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches"))
        .appendingPathComponent(name, isDirectory: true).appendingPathComponent("Previews", isDirectory: true)
    static var migrationParent: URL {
        isPreview ? libraryParent.appendingPathComponent(".legacy", isDirectory: true) : support
    }
    static var showPaperImport: Bool {
        isPreview && ProcessInfo.processInfo.arguments.contains("--show-paper-import")
    }
}

nonisolated struct AssetLocation: Codable, Equatable, Sendable {
    static let key = "assets.location.v1"
    static let marker = ".aoistitcher-assets"
    static let standard = LibraryEnvironment.libraryParent.appendingPathComponent("Assets", isDirectory: true)
    static var folderName: String { LibraryEnvironment.isPreview ? "AoiStitcher Preview Assets" : "AoiStitcher Assets" }
    let url: URL
    let id: UUID

    static func stored(in defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static var current: URL { stored()?.url ?? standard }
    static func directory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
    var online: Bool {
        guard Self.directory(url), Self.directory(url.appendingPathComponent("Papers")),
              Self.directory(url.appendingPathComponent("Watermarks")) else { return false }
        let file = url.appendingPathComponent(Self.marker)
        var info = stat()
        return lstat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_size == 36 && (try? Data(contentsOf: file)) == Data(id.uuidString.utf8)
    }
    static func available(_ folder: URL) -> Bool {
        guard let active = stored(), active.url.path == folder.deletingLastPathComponent().path else { return true }
        return active.online
    }
}

nonisolated enum PaperLibraryLocation {
    static let preferenceKey = "backgroundRootDirectory.v1"
    static let defaultRoot = AssetLocation.standard.appendingPathComponent("Papers", isDirectory: true)
    static let legacyRoot = LibraryEnvironment.migrationParent.appendingPathComponent("aoipic/PaperLibrary", isDirectory: true)
}

nonisolated enum PaperRecentContext: String, Sendable {
    case freeCanvas, gridCollage
}

nonisolated enum PaperRecentHistory {
    static let limit = 10

    private static func key(_ context: PaperRecentContext, root: URL) -> String {
        "paperLibrary.recent.\(context.rawValue).\(root.standardizedFileURL.path)"
    }

    static func ids(for context: PaperRecentContext, root: URL,
                    defaults: UserDefaults = .standard) -> [UUID] {
        (defaults.stringArray(forKey: key(context, root: root)) ?? [])
            .compactMap(UUID.init(uuidString:))
    }

    @discardableResult
    static func record(_ id: UUID, for context: PaperRecentContext, root: URL,
                       defaults: UserDefaults = .standard) -> [UUID] {
        let updated = Array(([id] + ids(for: context, root: root, defaults: defaults)
            .filter { $0 != id }).prefix(limit))
        defaults.set(updated.map(\.uuidString), forKey: key(context, root: root))
        return updated
    }

    static func copy(from source: URL, to destination: URL, defaults: UserDefaults = .standard) {
        for context in [PaperRecentContext.freeCanvas, .gridCollage] {
            let targetKey = key(context, root: destination)
            guard defaults.object(forKey: targetKey) == nil else { continue }
            defaults.set(ids(for: context, root: source, defaults: defaults).map(\.uuidString),
                         forKey: targetKey)
        }
    }
}

nonisolated struct PaperLibraryColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .white
        red = min(1, max(0, Double(rgb.redComponent)))
        green = min(1, max(0, Double(rgb.greenComponent)))
        blue = min(1, max(0, Double(rgb.blueComponent)))
        alpha = min(1, max(0, Double(rgb.alphaComponent)))
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    // Use the same sRGB pixel for the saved PNG and the collage background.
    var image: CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(red: red, green: green, blue: blue, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()
    }
}

nonisolated struct PaperLibraryItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var fileName: String
    var displayName: String
    var parentID: UUID? = nil
    var color: PaperLibraryColor? = nil
    var fileID: String? = nil
    var contentRevision: String? = nil
}

nonisolated struct PaperLibraryFolder: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var parentID: UUID? = nil
    var fileID: String? = nil
}

@MainActor final class PaperLibraryStore: ObservableObject {
    // All editors and settings use one writer per running app.
    private(set) static weak var activeSharedStore: PaperLibraryStore?
    static let shared: PaperLibraryStore = {
        let store = PaperLibraryStore()
        activeSharedStore = store
        return store
    }()
    static let paperPasteboardType = NSPasteboard.PasteboardType("com.aoipic.paper-url")
    nonisolated static var libraryDirectory: URL { AssetLocation.current.appendingPathComponent("Papers", isDirectory: true) }

    @Published private(set) var items: [PaperLibraryItem] = []
    @Published private(set) var folders: [PaperLibraryFolder] = []
    @Published private(set) var directory: URL
    @Published var transferring = false
    func activate(_ root: URL) {
        revision &+= 1
        directory = root.appendingPathComponent("Papers", isDirectory: true)
        transferring = false
        message = nil
        load()
    }
    @Published private(set) var isImporting = false
    @Published private(set) var isSavingCrop = false
    @Published var message: String?
    var isBusy: Bool { transferring || isImporting || isSavingCrop }

    private let trashOnDelete: Bool
    private var revision = 0
    private var isRefreshing = false
    private var canPersist = true
    private var indexURL: URL { Self.indexURL(in: directory) }

    nonisolated private struct Index: Codable, Equatable, Sendable {
        var version = 2
        var folders: [PaperLibraryFolder] = []
        var items: [PaperLibraryItem] = []
    }

    nonisolated private struct LegacyIndex: Codable {
        var folders: [PaperLibraryFolder]
        var items: [PaperLibraryItem]
    }

    nonisolated private struct ImportResult: Sendable {
        var imported = 0
        var failed = 0
    }

    nonisolated private enum LibraryError: LocalizedError {
        case missingRoot, invalidName, nestedRoot, staleItem, unreadableImage, unmanagedFile(String), busy
        var errorDescription: String? {
            switch self {
            case .missingRoot: "纸张文件夹不可用，请检查访问权限和磁盘空间。"
            case .busy: "纸张库正在处理其他任务，请完成后重试。"
            case .unmanagedFile(let name): "文件夹中有未列出的文件或已变动的内容“\(name)”。请先在访达中检查，未移走任何文件。"
            case .invalidName: "名称无效，或目标位置已有同名文件。"
            case .nestedRoot: "纸张目录重叠，已停止复制。"
            case .staleItem: "这张纸张已移动或删除，请刷新后重试。"
            case .unreadableImage: "无法读取图片或保存裁剪结果。"
            }
        }
    }

    init(directory: URL = PaperLibraryStore.libraryDirectory, trashOnDelete: Bool = true) {
        let root = directory.standardizedFileURL
        self.directory = root
        self.trashOnDelete = trashOnDelete
        let isConfiguredRoot = root == PaperLibraryLocation.defaultRoot
        guard AssetLocation.available(root) else { canPersist = false; return }
        if !FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        if isConfiguredRoot && !FileManager.default.fileExists(atPath: Self.indexURL(in: root).path) {
            do { try Self.migrateLegacy(from: PaperLibraryLocation.legacyRoot, to: root) }
            catch { message = "迁移旧纸张失败：\(error.localizedDescription)" }
        }
        if !LibraryEnvironment.isPreview, Self.isDirectory(root),
           let bundled = Bundle.main.url(forResource: "BundledPapers", withExtension: nil) {
            do { try Self.installBundledPapers(from: bundled, into: root) }
            catch { message = "安装内置纸张失败：\(error.localizedDescription)" }
        }
        load()
    }

    func load() {
        guard !isBusy else { return }
        do {
            guard AssetLocation.available(directory), Self.isDirectory(directory) else { throw LibraryError.missingRoot }
            if !FileManager.default.fileExists(atPath: indexURL.path) {
                try Self.migrateLegacy(from: directory, to: directory)
            }
            let previous = try Self.readIndex(in: directory)
            let updated = try Self.scan(directory, previous: previous)
            if updated != previous { try Self.writeIndex(updated, in: directory) }
            folders = updated.folders
            items = updated.items
            canPersist = true
            revision += 1
        } catch {
            canPersist = false
            message = "读取纸张失败：\(error.localizedDescription)"
        }
    }

    func refreshFromDisk() {
        guard !isBusy, !isRefreshing, AssetLocation.available(directory) else { return }
        guard canPersist else { load(); return }
        isRefreshing = true
        let root = directory
        let current = Index(folders: folders, items: items)
        let expectedRevision = revision
        Task {
            let result = await Task.detached(priority: .utility) {
                Result {
                    let disk = try Self.readIndex(in: root)
                    return (disk, try Self.scan(root, previous: disk))
                }
            }.value
            isRefreshing = false
            guard root == directory, expectedRevision == revision, !isBusy else { return }
            switch result {
            case .success(let (disk, updated)):
                guard updated != current || disk != updated else { return }
                do {
                    // Another writer may have saved an editable color while we scanned.
                    guard try Self.readIndex(in: root) == disk else { load(); return }
                    if disk != updated { try Self.writeIndex(updated, in: root) }
                    folders = updated.folders
                    items = updated.items
                    revision += 1
                } catch { message = "更新纸张目录失败：\(error.localizedDescription)" }
            case .failure(let error):
                canPersist = false
                message = "纸张文件夹不可用：\(error.localizedDescription)"
            }
        }
    }

    func url(for item: PaperLibraryItem) -> URL {
        folderURL(item.parentID).appendingPathComponent(item.fileName)
    }

    func url(for folderID: UUID?) -> URL { folderURL(folderID) }

    @discardableResult
    func createFolder(named name: String, parentID: UUID?) -> UUID? {
        guard canEdit, let name = cleanedName(name), validParent(parentID) else { return nil }
        let target = folderURL(parentID).appendingPathComponent(name, isDirectory: true)
        do {
            guard !FileManager.default.fileExists(atPath: target.path) else { throw LibraryError.invalidName }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            load()
            return folders.first { $0.parentID == parentID && $0.name == name }?.id
        } catch { message = "新建文件夹失败：\(error.localizedDescription)"; return nil }
    }

    @discardableResult
    func createColor(named name: String, color: NSColor, parentID: UUID?) -> PaperLibraryItem? {
        guard canEdit, let name = cleanedName(name), validParent(parentID) else { return nil }
        let target = Self.availableURL(in: folderURL(parentID), base: name, extension: "png")
        do {
            try Self.writeColor(color, to: target)
            load()
            guard let index = items.firstIndex(where: { $0.parentID == parentID && $0.fileName == target.lastPathComponent }) else {
                throw LibraryError.unreadableImage
            }
            var updated = items
            updated[index].color = PaperLibraryColor(color)
            try saveMetadata(items: updated)
            return updated[index]
        } catch {
            try? FileManager.default.removeItem(at: target)
            load()
            message = "新建纯色纸张失败：\(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    func renameItem(id: UUID, to name: String) -> Bool {
        guard canEdit, let item = items.first(where: { $0.id == id }), let name = cleanedName(name) else { return false }
        let source = url(for: item)
        let target = source.deletingLastPathComponent().appendingPathComponent(name + "." + source.pathExtension)
        return moveFile(source, to: target, action: "重命名纸张")
    }

    @discardableResult
    func renameFolder(id: UUID, to name: String) -> Bool {
        guard canEdit, folders.contains(where: { $0.id == id }), let name = cleanedName(name) else { return false }
        let source = folderURL(id)
        let target = source.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        return moveFile(source, to: target, action: "重命名文件夹")
    }

    func updateColor(id: UUID, color: NSColor) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        _ = updateColorPaper(id: id, name: item.displayName, color: color)
    }

    @discardableResult
    func updateColorPaper(id: UUID, name: String, color: NSColor) -> PaperLibraryItem? {
        guard canEdit, let item = items.first(where: { $0.id == id }), item.color != nil,
              let name = cleanedName(name) else { return nil }
        let oldURL = url(for: item)
        let target = oldURL.deletingLastPathComponent().appendingPathComponent(name + ".png")
        do {
            try verifyManagedItem(item)
            guard target == oldURL || !FileManager.default.fileExists(atPath: target.path) else { throw LibraryError.invalidName }
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Self.writeColor(color, to: temporary)
            try replaceImage(at: oldURL, with: temporary, target: target) {
                var updated = items
                guard let index = updated.firstIndex(where: { $0.id == id }) else { throw LibraryError.staleItem }
                updated[index].fileName = target.lastPathComponent
                updated[index].displayName = name
                updated[index].color = PaperLibraryColor(color)
                updated[index].fileID = Self.fileID(target)
                updated[index].contentRevision = Self.contentRevision(target)
                try saveMetadata(items: updated)
            }
            load()
            return items.first { $0.id == id }
        } catch { message = "编辑纯色纸张失败：\(error.localizedDescription)"; return nil }
    }

    func saveCroppedImage(_ image: CGImage, for original: PaperLibraryItem, asNew: Bool) async throws -> PaperLibraryItem {
        guard !isBusy, canPersist, let current = items.first(where: { $0.id == original.id }),
              current == original, current.color == nil else { throw LibraryError.staleItem }
        try verifyManagedItem(original)
        isSavingCrop = true
        defer { isSavingCrop = false }
        let oldURL = url(for: current)
        let destination = asNew
            ? Self.availableURL(in: oldURL.deletingLastPathComponent(), base: current.displayName + " 裁剪", extension: "png")
            : oldURL.pathExtension.lowercased() == "png"
                ? oldURL
                : Self.availableURL(in: oldURL.deletingLastPathComponent(), base: current.displayName, extension: "png")
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await Task.detached(priority: .userInitiated) { try Self.writePNG(image, to: temp) }.value
        try Task.checkCancellation()
        try verifyManagedItem(original)
        var saved: PaperLibraryItem?
        func recordSavedImage() throws {
            var value = current
            if asNew {
                value.id = UUID()
                value.displayName += " 裁剪"
            }
            value.fileName = destination.lastPathComponent
            value.fileID = Self.fileID(destination)
            value.contentRevision = Self.contentRevision(destination)
            var updated = items
            if asNew { updated.append(value) }
            else if let index = updated.firstIndex(where: { $0.id == current.id }) { updated[index] = value }
            try saveMetadata(items: updated)
            saved = value
        }
        if asNew {
            try FileManager.default.moveItem(at: temp, to: destination)
            do { try recordSavedImage() }
            catch { try? FileManager.default.removeItem(at: destination); throw error }
        } else {
            try replaceImage(at: oldURL, with: temp, target: destination, save: recordSavedImage)
        }
        isSavingCrop = false
        load()
        guard let saved else { throw LibraryError.unreadableImage }
        return items.first(where: { $0.id == saved.id }) ?? saved
    }

    @discardableResult
    func moveItem(id: UUID, to parentID: UUID?, beforeItemID: UUID? = nil) -> Bool {
        guard canEdit, validParent(parentID), let item = items.first(where: { $0.id == id }) else { return false }
        let source = url(for: item)
        let target = folderURL(parentID).appendingPathComponent(item.fileName)
        return moveFile(source, to: target, action: "移动纸张")
    }

    @discardableResult
    func moveFolder(id: UUID, to parentID: UUID?, beforeFolderID: UUID? = nil) -> Bool {
        guard canEdit, validParent(parentID), folders.contains(where: { $0.id == id }) else { return false }
        let source = folderURL(id)
        let parent = folderURL(parentID)
        guard !Self.isWithin(parent, source) else {
            message = "不能将文件夹移入它自己或它的子文件夹。"
            return false
        }
        return moveFile(source, to: parent.appendingPathComponent(source.lastPathComponent, isDirectory: true),
                        action: "移动文件夹")
    }

    private func verifyManagedItem(_ item: PaperLibraryItem) throws {
        let target = url(for: item)
        guard Self.isWithin(target, directory), let expected = item.fileID,
              expected == Self.fileID(target), item.contentRevision == Self.contentRevision(target),
              try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw LibraryError.staleItem
        }
    }

    func removeItem(id: UUID) {
        guard canEdit, let item = items.first(where: { $0.id == id }) else { return }
        let target = url(for: item)
        do {
            try verifyManagedItem(item)
            try discard(target)
            load()
        } catch { message = "删除纸张失败：\(error.localizedDescription)" }
    }

    func removeFolder(id: UUID) {
        guard canEdit, folders.contains(where: { $0.id == id }) else { return }
        do {
            try verifyManagedFolder(id)
            try discard(folderURL(id))
            load()
        } catch { message = "删除文件夹失败：\(error.localizedDescription)" }
    }

    /// The library hides documents, packages and links. Never trash them by
    /// moving their parent. Inspect the actual tree again at confirmation time.
    private func verifyManagedFolder(_ id: UUID) throws {
        let root = folderURL(id)
        let directories = Dictionary(grouping: folders, by: { folderURL($0.id).standardizedFileURL.path })
        let files = Dictionary(grouping: items, by: { url(for: $0).standardizedFileURL.path })
        func verify(_ folder: URL) throws {
            guard Self.isWithin(folder, directory),
                  let expected = directories[folder.standardizedFileURL.path]?.first?.fileID,
                  expected == Self.fileID(folder),
                  try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw LibraryError.unmanagedFile(folder.lastPathComponent)
            }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
            for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let info = try child.resourceValues(forKeys: keys)
                guard info.isSymbolicLink != true, info.isPackage != true else {
                    throw LibraryError.unmanagedFile(child.lastPathComponent)
                }
                if info.isDirectory == true {
                    try verify(child)
                } else if child.lastPathComponent == ".DS_Store" && info.isRegularFile == true {
                    continue
                } else {
                    guard info.isRegularFile == true,
                          let item = files[child.standardizedFileURL.path]?.first,
                          let expected = item.fileID, expected == Self.fileID(child),
                          item.contentRevision == Self.contentRevision(child) else {
                        throw LibraryError.unmanagedFile(child.lastPathComponent)
                    }
                }
            }
        }
        try verify(root)
    }

    func importPanel(into parentID: UUID? = nil) {
        guard canEdit, validParent(parentID) else { return }
        let panel = AppFilePanels.open(title: "导入纸张图片", prompt: "添加到纸张库")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "所选图片会复制到纸张库，原文件保留。可在「设置 → 存储管理」中打开纸张库。"
        if panel.runModal() == .OK { importURLs(panel.urls, into: parentID) }
    }

    func importFolderPanel(into parentID: UUID? = nil) {
        guard canEdit, validParent(parentID) else { return }
        let panel = AppFilePanels.open(title: "导入纸张文件夹", prompt: "添加到纸张库")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "文件夹及其中的图片会复制到纸张库，原文件保留。可在「设置 → 存储管理」中打开纸张库。"
        if panel.runModal() == .OK { importURLs(panel.urls, into: parentID) }
    }

    func importURLs(_ urls: [URL], into parentID: UUID? = nil) {
        guard canEdit, validParent(parentID), !urls.isEmpty else { return }
        isImporting = true
        let root = directory
        let destination = folderURL(parentID)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.copyImports(urls, to: destination, excluding: root) }
            }.value
            isImporting = false
            guard root == directory else { return }
            load()
            switch result {
            case .success(let value):
                if value.failed > 0 { message = "已添加 \(value.imported) 张纸张，\(value.failed) 项未能导入。" }
                else if value.imported == 0 { message = "没有找到可导入的图片。" }
            case .failure(let error): message = "导入纸张失败：\(error.localizedDescription)"
            }
        }
    }

    /// Merge without modifying the former library, preserving item identity and color metadata.
    nonisolated static func copyLibrary(from source: URL, to destination: URL) throws {
        guard isDirectory(source), isDirectory(destination) else { throw LibraryError.missingRoot }
        guard !isWithin(source, destination), !isWithin(destination, source) else {
            throw LibraryError.nestedRoot
        }
        var existing = try scan(destination, previous: readIndex(in: destination))
        let sourceIndex = try scan(source, previous: readIndex(in: source))
        var mappedFolders: [UUID: URL] = [:]
        var mappedIDs: [UUID: UUID] = [:]
        var usedIDs = Set(existing.folders.map(\.id) + existing.items.map(\.id))
        let existingFolderPaths = Dictionary(uniqueKeysWithValues: existing.folders.map {
            (path(for: $0.id, folders: existing.folders, root: destination).path, $0)
        })
        var createdFiles: [URL] = []
        var createdFolders: [URL] = []
        var copiedFolders: [PaperLibraryFolder] = []
        do {
            for folder in sourceIndex.folders {
                let parent = folder.parentID.flatMap { mappedFolders[$0] } ?? destination
                let target = parent.appendingPathComponent(folder.name, isDirectory: true)
                if !FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                    createdFolders.append(target)
                }
                guard isDirectory(target), isWithin(target, destination),
                      try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw LibraryError.invalidName
                }
                mappedFolders[folder.id] = target
                if let existingFolder = existingFolderPaths[target.path] {
                    mappedIDs[folder.id] = existingFolder.id
                } else {
                    var copy = folder
                    if !usedIDs.insert(copy.id).inserted { copy.id = UUID(); usedIDs.insert(copy.id) }
                    copy.parentID = folder.parentID.flatMap { mappedIDs[$0] }
                    copy.fileID = fileID(target)
                    copiedFolders.append(copy)
                    mappedIDs[folder.id] = copy.id
                }
            }
            var copiedItems: [PaperLibraryItem] = []
            for item in sourceIndex.items {
                let sourceURL = path(for: item, folders: sourceIndex.folders, root: source)
                if let index = existing.items.firstIndex(where: { $0.id == item.id }) {
                    let prior = existing.items[index]
                    let previousURL = path(for: prior, folders: existing.folders, root: destination)
                    if prior.color == item.color && FileManager.default.contentsEqual(
                        atPath: sourceURL.path, andPath: previousURL.path
                    ) { continue }
                    // The former destination may contain an earlier version of this
                    // paper. Preserve both files, keeping the live ID on the new edit.
                    usedIDs.remove(prior.id)
                    existing.items[index].id = UUID()
                    usedIDs.insert(existing.items[index].id)
                }
                let parent = item.parentID.flatMap { mappedFolders[$0] } ?? destination
                let desired = parent.appendingPathComponent(item.fileName)
                let target = FileManager.default.fileExists(atPath: desired.path)
                    ? availableURL(in: parent, base: item.displayName, extension: desired.pathExtension)
                    : desired
                try FileManager.default.copyItem(at: sourceURL, to: target)
                createdFiles.append(target)
                var copy = item
                if !usedIDs.insert(copy.id).inserted { copy.id = UUID(); usedIDs.insert(copy.id) }
                copy.parentID = item.parentID.flatMap { mappedIDs[$0] }
                copy.fileName = target.lastPathComponent
                copy.displayName = target.deletingPathExtension().lastPathComponent
                copy.fileID = fileID(target)
                copy.contentRevision = contentRevision(target)
                copiedItems.append(copy)
            }
            let merged = Index(folders: existing.folders + copiedFolders,
                               items: existing.items + copiedItems)
            try writeIndex(merged, in: destination)
        } catch {
            for file in createdFiles.reversed() { try? FileManager.default.removeItem(at: file) }
            // Only remove directories still empty after rolling back our files.
            for folder in createdFolders.reversed() { _ = rmdir(folder.path) }
            throw error
        }
    }

    private var canEdit: Bool {
        guard canPersist, AssetLocation.available(directory), Self.isDirectory(directory) else {
            message = "纸张文件夹不可用，请检查访问权限和磁盘空间。"
            return false
        }
        return !isBusy
    }

    private func validParent(_ id: UUID?) -> Bool {
        guard let id else { return true }
        let target = folderURL(id)
        guard let expected = folders.first(where: { $0.id == id })?.fileID,
              Self.fileID(target) == expected, Self.isWithin(target, directory) else {
            message = "目标文件夹已移动或更改，请刷新后重试。"
            return false
        }
        return true
    }

    private func cleanedName(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("."), !value.contains("/"), !value.contains(":") else {
            message = "名称不能以点开头，也不能包含斜杠或冒号。"
            return nil
        }
        return value
    }

    private func folderURL(_ id: UUID?) -> URL {
        guard let id else { return directory }
        var names: [String] = []
        var current: UUID? = id
        var visited: Set<UUID> = []
        while let folderID = current, visited.insert(folderID).inserted,
              let folder = folders.first(where: { $0.id == folderID }) {
            names.append(folder.name)
            current = folder.parentID
        }
        return names.reversed().reduce(directory) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    private func saveMetadata(items updated: [PaperLibraryItem]) throws {
        guard try Self.readIndex(in: directory) == Index(folders: folders, items: items) else {
            throw LibraryError.staleItem
        }
        try Self.writeIndex(Index(folders: folders, items: updated), in: directory)
        items = updated
        revision += 1
    }

    private func replaceImage(at original: URL, with temporary: URL, target: URL,
                              save: () throws -> Void) throws {
        let backup = original.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).backup")
        let newIdentity = Self.fileID(temporary)
        try FileManager.default.moveItem(at: original, to: backup)
        do {
            try FileManager.default.moveItem(at: temporary, to: target)
            try save()
            try? FileManager.default.removeItem(at: backup)
        } catch {
            // A file created by Finder between the two moves belongs to the user.
            if let newIdentity, Self.fileID(target) == newIdentity { try? FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: backup, to: original)
            throw error
        }
    }

    private func moveFile(_ source: URL, to target: URL, action: String) -> Bool {
        guard source != target else { return true }
        do {
            guard Self.isWithin(source, directory), Self.isWithin(target, directory),
                  !FileManager.default.fileExists(atPath: target.path) else { throw LibraryError.invalidName }
            if let item = items.first(where: { url(for: $0) == source }) {
                try verifyManagedItem(item)
            } else {
                guard let expected = folders.first(where: { folderURL($0.id) == source })?.fileID,
                      Self.fileID(source) == expected else { throw LibraryError.staleItem }
            }
            try FileManager.default.moveItem(at: source, to: target)
            load()
            return true
        } catch { message = "\(action)失败：\(error.localizedDescription)"; return false }
    }

    private func discard(_ url: URL) throws {
        if trashOnDelete { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        else { try FileManager.default.removeItem(at: url) }
    }

    nonisolated private static func indexURL(in root: URL) -> URL {
        root.appendingPathComponent(".aoistitcher", isDirectory: true).appendingPathComponent("index.json")
    }

    nonisolated static func installBundledPapers(from bundled: URL, into root: URL) throws {
        guard isDirectory(bundled), isDirectory(root) else { return }
        try validateIndexDirectory(root)
        let marker = root.appendingPathComponent(".aoistitcher/installed-papers.json")
        var installed = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: marker))) ?? [])
        let previouslyInstalled = installed
        let manager = FileManager.default
        func visit(_ directory: URL, relative: String) throws {
            let children = try manager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
            for child in children {
                let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                 .isSymbolicLinkKey, .isPackageKey])
                guard values.isSymbolicLink != true, values.isPackage != true else { continue }
                let path = relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent
                if values.isDirectory == true {
                    try visit(child, relative: path)
                } else if values.isRegularFile == true,
                          LibraryImageFile.accepts(child),
                          !installed.contains(path) {
                    let target = root.appendingPathComponent(path)
                    try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !manager.fileExists(atPath: target.path) { try manager.copyItem(at: child, to: target) }
                    installed.insert(path)
                }
            }
        }
        try visit(bundled, relative: "")
        guard installed != previouslyInstalled else { return }
        try manager.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(installed.sorted()).write(to: marker, options: .atomic)
    }

    nonisolated private static func validateIndexDirectory(_ root: URL) throws {
        let index = indexURL(in: root)
        for url in [index.deletingLastPathComponent(), index] {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw LibraryError.invalidName
            }
        }
    }

    nonisolated private static func readIndex(in root: URL) throws -> Index {
        try validateIndexDirectory(root)
        let url = indexURL(in: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return Index() }
        let value = try JSONDecoder().decode(Index.self, from: Data(contentsOf: url))
        guard value.version == 2, Set(value.items.map(\.id)).count == value.items.count,
              Set(value.folders.map(\.id)).count == value.folders.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }

    nonisolated private static func writeIndex(_ index: Index, in root: URL) throws {
        try validateIndexDirectory(root)
        let url = indexURL(in: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(index).write(to: url, options: .atomic)
    }

    // Called only on a private staging tree after byte-for-byte verification.
    nonisolated static func reindexCopy(from source: URL, to target: URL) throws {
        var copy = try scan(source, previous: readIndex(in: source))
        for i in copy.folders.indices {
            copy.folders[i].fileID = fileID(path(for: copy.folders[i].id, folders: copy.folders, root: target))
        }
        for i in copy.items.indices {
            let file = path(for: copy.items[i], folders: copy.folders, root: target)
            copy.items[i].fileID = fileID(file)
            copy.items[i].contentRevision = contentRevision(file)
        }
        guard try scan(target, previous: copy) == copy else { throw LibraryError.staleItem }
        try writeIndex(copy, in: target)
    }

    nonisolated private static func scan(_ root: URL, previous: Index) throws -> Index {
        guard isDirectory(root) else { throw LibraryError.missingRoot }
        let legacyFlatNames: Set<String>
        if FileManager.default.fileExists(atPath: indexURL(in: root).path),
           let legacy = try? readLegacy(in: root) {
            let backup = root.appendingPathComponent(".aoistitcher/legacy-backup", isDirectory: true)
            legacyFlatNames = Set(legacy.items.compactMap {
                $0.color == nil && !FileManager.default.fileExists(atPath: backup.appendingPathComponent($0.fileName).path)
                    ? $0.fileName : nil
            })
        } else {
            legacyFlatNames = []
        }
        let oldFolders = previous.folders
        let oldItems = previous.items
        var folderPaths: [UUID: String] = [:]
        for folder in oldFolders {
            folderPaths[folder.id] = path(for: folder.id, folders: oldFolders, root: root).path
        }
        let oldItemsByID = Dictionary(uniqueKeysWithValues: oldItems.map { ($0.id, $0) })
        var foldersByFileID: [String: UUID] = [:]
        var itemsByFileID: [String: UUID] = [:]
        var foldersByPath: [String: UUID] = [:]
        var itemsByPath: [String: UUID] = [:]
        for folder in oldFolders {
            if let id = folder.fileID { foldersByFileID[id] = folder.id }
            if let path = folderPaths[folder.id] {
                foldersByPath[URL(fileURLWithPath: path).resolvingSymlinksInPath().path] = folder.id
            }
        }
        for item in oldItems {
            if let id = item.fileID { itemsByFileID[id] = item.id }
            let parent = item.parentID.flatMap { folderPaths[$0] }.map { URL(fileURLWithPath: $0) } ?? root
            itemsByPath[parent.appendingPathComponent(item.fileName).resolvingSymlinksInPath().path] = item.id
        }
        var result = Index()
        var used: Set<UUID> = []
        func walk(_ parent: URL, parentID: UUID?) throws {
            let children = try FileManager.default.contentsOfDirectory(at: parent,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey, .isSymbolicLinkKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for child in children {
                if parentID == nil && legacyFlatNames.contains(child.lastPathComponent) { continue }
                let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                 .isSymbolicLinkKey, .isPackageKey])
                guard values.isSymbolicLink != true, values.isPackage != true else { continue }
                let identifier = fileID(child)
                let childPath = child.resolvingSymlinksInPath().path
                if values.isDirectory == true {
                    let matched = identifier.flatMap { foldersByFileID[$0] } ?? foldersByPath[childPath]
                    let id = matched.flatMap { used.insert($0).inserted ? $0 : nil } ?? UUID()
                    result.folders.append(PaperLibraryFolder(id: id, name: child.lastPathComponent,
                                                              parentID: parentID, fileID: identifier))
                    try walk(child, parentID: id)
                } else if values.isRegularFile == true,
                          LibraryImageFile.accepts(child) {
                    let matched = identifier.flatMap { itemsByFileID[$0] } ?? itemsByPath[childPath]
                    let previous = matched.flatMap { oldItemsByID[$0] }
                    let revision = contentRevision(child)
                    if previous == nil || previous?.fileID != identifier || previous?.contentRevision != revision {
                        guard let source = CGImageSourceCreateWithURL(child as CFURL, nil),
                              CGImageSourceGetCount(source) > 0 else { continue }
                    }
                    let id = matched.flatMap { used.insert($0).inserted ? $0 : nil } ?? UUID()
                    let old = oldItemsByID[id]
                    result.items.append(PaperLibraryItem(id: id, fileName: child.lastPathComponent,
                        displayName: child.deletingPathExtension().lastPathComponent, parentID: parentID,
                        color: old?.contentRevision == revision && old?.fileID == identifier ? old?.color : nil,
                        fileID: identifier, contentRevision: revision))
                }
            }
        }
        try walk(root, parentID: nil)
        return result
    }

    nonisolated private static func path(for id: UUID, folders: [PaperLibraryFolder], root: URL) -> URL {
        var names: [String] = []
        var current: UUID? = id
        var visited: Set<UUID> = []
        while let folderID = current, visited.insert(folderID).inserted,
              let folder = folders.first(where: { $0.id == folderID }) {
            names.append(folder.name)
            current = folder.parentID
        }
        return names.reversed().reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    nonisolated private static func path(for item: PaperLibraryItem, folders: [PaperLibraryFolder], root: URL) -> URL {
        (item.parentID.map { path(for: $0, folders: folders, root: root) } ?? root)
            .appendingPathComponent(item.fileName)
    }

    nonisolated private static func fileID(_ url: URL) -> String? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { return nil }
        return "\(value.st_dev):\(value.st_ino)"
    }

    nonisolated private static func contentRevision(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        return "\(values.fileSize ?? 0):\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    nonisolated private static func isWithin(_ url: URL, _ root: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        return path == base || path.hasPrefix(base + "/")
    }

    nonisolated private static func availableURL(in parent: URL, base: String, extension ext: String) -> URL {
        var suffix = 1
        var url = parent.appendingPathComponent(base + (ext.isEmpty ? "" : "." + ext))
        while FileManager.default.fileExists(atPath: url.path) {
            suffix += 1
            url = parent.appendingPathComponent("\(base) \(suffix)" + (ext.isEmpty ? "" : "." + ext))
        }
        return url
    }

    nonisolated private static func writeColor(_ color: NSColor, to url: URL) throws {
        guard let image = PaperLibraryColor(color).image else { throw LibraryError.unreadableImage }
        try writePNG(image, to: url)
    }

    nonisolated private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw LibraryError.unreadableImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw LibraryError.unreadableImage }
    }

    nonisolated private static func copyImports(_ urls: [URL], to destination: URL, excluding root: URL) throws -> ImportResult {
        var result = ImportResult()
        var visited: Set<String> = []
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        func visit(_ source: URL, into parent: URL) {
            let canonical = source.standardizedFileURL.resolvingSymlinksInPath()
            guard !isWithin(canonical, root), visited.insert(canonical.path).inserted else { return }
            do {
                let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                   .isSymbolicLinkKey, .isHiddenKey, .isPackageKey])
                guard values.isHidden != true, values.isSymbolicLink != true, values.isPackage != true else { return }
                if values.isDirectory == true {
                    let folder = availableURL(in: parent, base: source.lastPathComponent, extension: "")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    let children = try FileManager.default.contentsOfDirectory(at: source,
                        includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    for child in children { visit(child, into: folder) }
                } else if values.isRegularFile == true,
                          LibraryImageFile.accepts(source),
                          let image = CGImageSourceCreateWithURL(source as CFURL, nil),
                          CGImageSourceGetCount(image) > 0 {
                    let target = availableURL(in: parent, base: source.deletingPathExtension().lastPathComponent,
                                              extension: source.pathExtension)
                    try FileManager.default.copyItem(at: source, to: target)
                    result.imported += 1
                }
            } catch { result.failed += 1 }
        }
        for url in urls { visit(url, into: destination) }
        return result
    }

    nonisolated private static func readLegacy(in root: URL) throws -> LegacyIndex? {
        let oldIndex = root.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: oldIndex.path) else { return nil }
        let data = try Data(contentsOf: oldIndex)
        let contents: Any
        do { contents = try JSONSerialization.jsonObject(with: data) }
        catch {
            if root == PaperLibraryLocation.legacyRoot { throw error }
            return nil
        }
        let decoder = JSONDecoder()
        if let object = contents as? [String: Any] {
            guard object["folders"] != nil, object["items"] != nil else { return nil }
            return try decoder.decode(LegacyIndex.self, from: data)
        }
        if let objects = contents as? [[String: Any]],
           !objects.isEmpty || root == PaperLibraryLocation.legacyRoot,
           objects.allSatisfy({ $0["id"] != nil && $0["fileName"] != nil }) {
            return LegacyIndex(folders: [], items: try decoder.decode([PaperLibraryItem].self, from: data))
        }
        return nil
    }

    nonisolated private static func migrateLegacy(from source: URL, to destination: URL) throws {
        let oldIndex = source.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: oldIndex.path), isDirectory(destination),
              !FileManager.default.fileExists(atPath: indexURL(in: destination).path) else { return }
        guard let legacy = try readLegacy(in: source) else { return }
        var targetFolders: [UUID: URL] = [:]
        var result = Index()
        var pending = Set<UUID>()
        var createdFiles: [URL] = []
        var createdFolders: [URL] = []
        let oldFolders = Dictionary(uniqueKeysWithValues: legacy.folders.map { ($0.id, $0) })
        func materialize(_ folder: PaperLibraryFolder) throws -> URL {
            if let existing = targetFolders[folder.id] { return existing }
            guard pending.insert(folder.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            defer { pending.remove(folder.id) }
            let parent: URL
            if let parentID = folder.parentID {
                guard let parentFolder = oldFolders[parentID] else { throw CocoaError(.fileReadCorruptFile) }
                parent = try materialize(parentFolder)
            } else {
                parent = destination
            }
            let target = parent.appendingPathComponent(folder.name, isDirectory: true)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                createdFolders.append(target)
            }
            guard isDirectory(target) else { throw LibraryError.invalidName }
            targetFolders[folder.id] = target
            var updated = folder
            updated.fileID = fileID(target)
            result.folders.append(updated)
            return target
        }
        do {
            for folder in legacy.folders { _ = try materialize(folder) }
            for item in legacy.items {
                let parent = item.parentID.flatMap { targetFolders[$0] } ?? destination
                let ext = item.color == nil ? URL(fileURLWithPath: item.fileName).pathExtension : "png"
                let target = availableURL(in: parent, base: item.displayName, extension: ext.isEmpty ? "png" : ext)
                if let color = item.color {
                    try writeColor(color.nsColor, to: target)
                } else {
                    let oldFile = source.appendingPathComponent(item.fileName)
                    guard FileManager.default.fileExists(atPath: oldFile.path) else { continue }
                    try FileManager.default.copyItem(at: oldFile, to: target)
                }
                createdFiles.append(target)
                var updated = item
                updated.fileName = target.lastPathComponent
                updated.fileID = fileID(target)
                updated.contentRevision = contentRevision(target)
                result.items.append(updated)
            }
            try writeIndex(result, in: destination)
        } catch {
            for file in createdFiles.reversed() { try? FileManager.default.removeItem(at: file) }
            // Only remove directories still empty after rolling back our files.
            for folder in createdFolders.reversed() { _ = rmdir(folder.path) }
            throw error
        }
        if source == destination {
            let backup = destination.appendingPathComponent(".aoistitcher/legacy-backup", isDirectory: true)
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            for item in legacy.items where item.color == nil {
                let oldFile = source.appendingPathComponent(item.fileName)
                let target = backup.appendingPathComponent(item.fileName)
                if FileManager.default.fileExists(atPath: oldFile.path), !FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.moveItem(at: oldFile, to: target)
                }
            }
        }
    }
}
