import Foundation
import CryptoKit
import Darwin

/// Copy into a sibling staging directory on the destination volume. A saved
/// location points only to a published, verified pair, never to partial files.
nonisolated enum AssetTransfer {
    struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    struct Entry: Equatable, Sendable {
        let size: Int64
        let revision: SourceFileRevision?
        var folder: Bool { revision == nil }
    }
    typealias Inventory = [String: Entry]
    struct Receipt: Sendable {
        let old: AssetLocation
        let new: AssetLocation
        let original: Inventory
        let verified: Inventory
        let backup: URL?
        let projects: URL
    }

    static func register(_ location: AssetLocation, defaults: UserDefaults) throws {
        guard location.online else { throw Problem("无法验证素材库，请检查磁盘连接。") }
        let value = try JSONEncoder().encode(location)
        let previous = defaults.data(forKey: AssetLocation.key)
        defaults.set(value, forKey: AssetLocation.key)
        guard defaults.synchronize(), AssetLocation.stored(in: defaults) == location else {
            defaults.set(previous, forKey: AssetLocation.key)
            throw Problem("无法保存素材库位置，已保留原库。")
        }
    }

    static func copyPreferences(_ old: URL, _ new: URL, defaults: UserDefaults) {
        for context in [PaperRecentContext.freeCanvas, .gridCollage] {
            for stem in ["paperLibrary.recent.", "paperLibrary.browser."] {
                let key = stem + context.rawValue + "."
                let from = key + old.path, to = key + new.path
                let values = defaults.dictionaryRepresentation()
                for name in values.keys where name == to || name.hasPrefix(to + ".offset.") {
                    defaults.removeObject(forKey: name)
                }
                for (name, value) in values where name == from || name.hasPrefix(from + ".offset.") {
                    defaults.set(value, forKey: to + name.dropFirst(from.count))
                }
            }
        }
    }

    private static func inventory(_ root: URL) throws -> Inventory {
        let fm = FileManager.default
        var result: Inventory = [:]
        func visit(_ dir: URL, _ prefix: String) throws {
            guard AssetLocation.directory(dir) else { throw LibraryLocation.LocationError.invalidFolder }
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let name = prefix + file.lastPathComponent
                var info = stat()
                guard lstat(file.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    result[name] = Entry(size: 0, revision: nil)
                    try visit(file, name + "/")
                case S_IFREG:
                    if file.lastPathComponent == ".DS_Store" { continue }
                    guard let revision = SourceFileRevision(file) else { throw CocoaError(.fileReadUnknown) }
                    result[name] = Entry(size: info.st_size, revision: revision)
                default: throw Problem("素材库包含链接或特殊文件「\(name)」，请先在访达中检查。")
                }
            }
        }
        try visit(root, "")
        return result
    }

    private static func digest(_ file: URL) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize()
    }

    static func migrate(_ old: AssetLocation, to target: URL, standard: URL,
                        projects: URL, cache: URL, defaults: UserDefaults,
                        progress: @Sendable (Double) -> Void) throws -> Receipt {
        let fm = FileManager.default
        guard old.online, AssetLocation.stored(in: defaults) == old else { throw Problem("请先重新连接原素材库。") }
        let parent = target.deletingLastPathComponent()
        guard AssetLocation.directory(parent), fm.isWritableFile(atPath: parent.path) else {
            throw Problem("目标位置不可写，请检查磁盘和访问权限。")
        }
        try LibraryLocation.check(target, separateFrom: [old.url, projects, cache])
        if target.path != standard.path {
            try LibraryLocation.check(target, separateFrom: [standard.deletingLastPathComponent()])
        }
        var backup: URL?
        if fm.fileExists(atPath: target.path) {
            // Never displace unrelated folders. Only a previous managed default
            // can be archived, and only on an explicit restore operation.
            guard target.path == standard.path, AssetLocation.directory(target),
                  let prior = defaults.string(forKey: "assets.previousDefault.v1").flatMap(UUID.init(uuidString:)),
                  AssetLocation(url: target, id: prior).online else {
                throw Problem("目标中已有同名文件夹。请选择其他位置，原有内容不会被覆盖。")
            }
            backup = parent.appendingPathComponent("Assets Backup " + UUID().uuidString, isDirectory: true)
        }
        let files = try inventory(old.url)
        let bytes = files.values.reduce(Int64(0)) { $0 + $1.size }
        let capacity = try parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard let capacity, Int64(capacity) >= bytes + 1_048_576 else {
            throw Problem("无法确认目标磁盘有足够空间，请释放空间或选择其他磁盘。")
        }
        let stage = parent.appendingPathComponent(".aoi-transfer-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        let stagedID = try stage.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        defer {
            if let stagedID, let item = try? stage.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
               stagedID.isEqual(item) { try? fm.removeItem(at: stage) }
        }
        var completed: Int64 = 0
        var lastPercent = -1
        for name in files.keys.sorted() {
            try Task.checkCancellation()
            guard let entry = files[name] else { continue }
            let from = old.url.appendingPathComponent(name), to = stage.appendingPathComponent(name)
            if entry.folder {
                try fm.createDirectory(at: to, withIntermediateDirectories: false)
            } else {
                try entry.revision?.validate(from)
                try fm.copyItem(at: from, to: to)
                guard try digest(from) == digest(to) else { throw Problem("「\(name)」校验失败，已停止迁移。") }
                completed += entry.size
                let percent = Int(Double(completed) * 95 / Double(max(1, bytes)))
                if percent != lastPercent { lastPercent = percent; progress(Double(percent) / 100) }
            }
        }
        try Task.checkCancellation()
        try PaperLibraryStore.reindexCopy(from: old.url.appendingPathComponent("Papers"),
                                          to: stage.appendingPathComponent("Papers"))
        let marks = stage.appendingPathComponent("Watermarks")
        let imported = try WatermarkFolder.load(marks)
        let expected = try WatermarkFolder.snapshot(old.url.appendingPathComponent("Watermarks"))
        guard imported.items.map(\.id) == expected.items.map(\.id),
              imported.items.map(\.note) == expected.items.map(\.note) else { throw Problem("水印记录校验失败。") }
        let new = AssetLocation(url: target, id: UUID())
        try Data(new.id.uuidString.utf8).write(to: stage.appendingPathComponent(AssetLocation.marker), options: .atomic)
        guard old.online, try inventory(old.url) == files, AssetLocation.stored(in: defaults) == old else {
            throw Problem("复制期间原素材库发生变化，请重试。")
        }
        let verified = try inventory(stage)
        try Task.checkCancellation()
        if let backup { try fm.moveItem(at: target, to: backup) }
        var published = false
        do {
            try fm.moveItem(at: stage, to: target)
            published = true
            if old.url.path == standard.path { defaults.set(old.id.uuidString, forKey: "assets.previousDefault.v1") }
            try register(new, defaults: defaults)
        } catch {
            if published && new.online { try? fm.moveItem(at: target, to: stage) }
            if let backup { try? fm.moveItem(at: backup, to: target) }
            throw error
        }
        copyPreferences(old.url.appendingPathComponent("Papers"), target.appendingPathComponent("Papers"), defaults: defaults)
        progress(1)
        return Receipt(old: old, new: new, original: files, verified: verified, backup: backup, projects: projects)
    }

    static func checkCleanup(_ receipt: Receipt, defaults: UserDefaults) throws {
        // A user may also have referenced a library image as a project photo.
        // Moving its parent to Trash would break that project.
        let fm = FileManager.default
        let rootPath = receipt.old.url.resolvingSymlinksInPath().path.lowercased() + "/"
        for folder in try fm.contentsOfDirectory(at: receipt.projects, includingPropertiesForKeys: nil)
            where UUID(uuidString: folder.lastPathComponent) != nil {
            guard AssetLocation.directory(folder) else { throw LibraryLocation.LocationError.invalidFolder }
            for name in ["project.json", "project.unsaved.json"] {
                let metadata = folder.appendingPathComponent(name)
                if name == "project.unsaved.json", !fm.fileExists(atPath: metadata.path) { continue }
                let doc = try JSONDecoder().decode(ProjectDocument.self, from: Data(contentsOf: metadata))
                for asset in doc.assets where asset.isReference {
                    if let path = asset.sourcePath,
                       URL(fileURLWithPath: path).resolvingSymlinksInPath().path.lowercased().hasPrefix(rootPath) {
                        throw Problem("项目「\(doc.name)」仍引用原素材库中的照片，已保留原库。")
                    }
                }
            }
        }
        guard receipt.new.online, receipt.old.online, AssetLocation.stored(in: defaults) == receipt.new,
              try inventory(receipt.old.url) == receipt.original, try inventory(receipt.new.url) == receipt.verified else {
            throw Problem("素材库已变化或磁盘已断开，未清理原库。")
        }
    }

    static func trashOld(_ receipt: Receipt, defaults: UserDefaults) throws {
        try checkCleanup(receipt, defaults: defaults)
        try FileManager.default.trashItem(at: receipt.old.url, resultingItemURL: nil)
    }
}
