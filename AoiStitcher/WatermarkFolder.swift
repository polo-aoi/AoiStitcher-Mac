import Foundation
import Darwin
import ImageIO

nonisolated enum WatermarkLocation {
    static let key = "watermarkRootDirectory.v2"
    static let migratedKey = "watermarkExternalLibraryMigrated.v2"
    static var directory: URL { AssetLocation.current.appendingPathComponent("Watermarks", isDirectory: true) }

    static var legacy: URL {
        LibraryEnvironment.migrationParent.appendingPathComponent("aoipic/WatermarkLibrary", isDirectory: true)
    }

}

/// Image files are authoritative. The small hidden index associates IDs and notes
/// with file identities, and can be reconstructed from an ordinary Finder folder.
nonisolated enum WatermarkFolder {
    struct Snapshot: Equatable, Sendable {
        var items: [WatermarkLibraryItem] = []
        var folders: [String] = []
    }
    private struct Index: Codable {
        var version = 2
        var items: [WatermarkLibraryItem]
    }

    static func index(_ root: URL) -> URL { root.appendingPathComponent(".aoistitcher-watermarks.json") }

    static func requireFolder(_ url: URL, create: Bool = false) throws {
        if create && !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw WatermarkLibraryError.fileOperation("水印文件夹不可用，请检查访问权限和磁盘空间。")
        }
    }

    static func safePath(_ path: String) -> Bool {
        !path.isEmpty && !path.utf8.contains(0) &&
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    static func folder(_ relative: String, in root: URL, create: Bool = false) throws -> URL {
        try requireFolder(root)
        if relative.isEmpty { return root }
        guard safePath(relative) else { throw WatermarkLibraryError.invalidIndex }
        var current = root
        for part in relative.split(separator: "/") {
            current.appendPathComponent(String(part), isDirectory: true)
            try requireFolder(current, create: create)
        }
        return current
    }

    private static func read(_ file: URL, version: Int) throws -> [WatermarkLibraryItem] {
        var info = stat()
        if lstat(file.path, &info) != 0 {
            if errno == ENOENT { return [] }
            throw WatermarkLibraryError.indexUnreadable
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw WatermarkLibraryError.invalidIndex }
        let decoded = try JSONDecoder().decode(Index.self, from: Data(contentsOf: file))
        guard decoded.version == version else { throw WatermarkLibraryError.unsupportedIndexVersion }
        let rows = decoded.items
        guard rows.allSatisfy({ safePath($0.fileName) && (version != 1 || (!$0.fileName.contains("/") && $0.fileName.lowercased().hasSuffix(".png"))) }),
              Set(rows.map(\.id)).count == rows.count,
              Set(rows.map(\.fileName)).count == rows.count else { throw WatermarkLibraryError.invalidIndex }
        return rows
    }

    static func write(_ items: [WatermarkLibraryItem], in root: URL) throws {
        try requireFolder(root)
        let url = index(root)
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFREG { throw WatermarkLibraryError.invalidIndex }
        try JSONEncoder().encode(Index(items: items)).write(to: url, options: .atomic)
    }

    static func attributes(_ file: URL) -> (id: String, revision: String)? {
        var s = stat()
        guard lstat(file.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return ("\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec).\(s.st_birthtimespec.tv_nsec)",
                "\(s.st_size):\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)")
    }

    static func readableImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
    }

    static func scan(_ root: URL, previous: [WatermarkLibraryItem]) throws -> Snapshot {
        try requireFolder(root)
        let byPath = Dictionary(uniqueKeysWithValues: previous.map { ($0.fileName, $0) })
        var byID: [String:WatermarkLibraryItem] = [:]
        for item in previous { if let id = item.fileID { byID[id] = item } }
        var found: [(String,String,String)] = []
        var result = Snapshot()
        func visit(_ dir: URL, prefix: String) throws {
            let children = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for file in children {
                try Task.checkCancellation()
                let path = prefix + file.lastPathComponent
                guard safePath(path) else { continue }
                var st = stat()
                guard lstat(file.path, &st) == 0 else { continue }
                if st.st_mode & S_IFMT == S_IFDIR {
                    guard (try? file.resourceValues(forKeys: [.isPackageKey]).isPackage) != true else { continue }
                    result.folders.append(path)
                    try visit(file, prefix: path + "/")
                } else if st.st_mode & S_IFMT == S_IFREG,
                          LibraryImageFile.accepts(file),
                          let info = attributes(file) {
                    let previous = byID[info.id]
                    guard previous?.revision == info.revision || readableImage(file) else { continue }
                    found.append((path, info.id, info.revision))
                }
            }
        }
        try visit(root, prefix: "")
        let present = Set(found.map { $0.1 })
        var used = Set<UUID>()
        for (path, fileID, revision) in found {
            let old = byPath[path]
            // An in-place replacement retains its identity. On rename plus a new
            // file at the old path, the renamed file keeps the original ID.
            let sameName = old?.fileID == fileID || !present.contains(old?.fileID ?? "")
            var previous = sameName ? old : nil
            if previous == nil { previous = byID[fileID] }
            if let id = previous?.id, used.contains(id) { previous = nil }
            let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            var row = previous ?? WatermarkLibraryItem(name: base, fileName: path)
            if row.fileName != path { row.name = base }
            row.fileName = path
            row.fileID = fileID
            row.revision = revision
            used.insert(row.id)
            result.items.append(row)
        }
        let order = Dictionary(uniqueKeysWithValues: previous.enumerated().map { ($0.element.id, $0.offset) })
        result.items.sort { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
        return result
    }

    static func snapshot(_ root: URL) throws -> Snapshot {
        try scan(root, previous: read(index(root), version: 2))
    }

    static func load(_ root: URL) throws -> Snapshot {
        let old = try read(index(root), version: 2)
        let snapshot = try scan(root, previous: old)
        if old != snapshot.items { try write(snapshot.items, in: root) }
        return snapshot
    }

    static func cleanName(_ proposed: String, fallback: String) -> String {
        let safe = proposed.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ":/")))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return safe.isEmpty ? fallback : safe
    }

    /// Keep original bytes and extension. Never replace an existing file.
    static func copy(_ source: URL, into parent: URL, stem: String) throws -> URL {
        let fm = FileManager.default
        guard attributes(source) != nil, readableImage(source) else { throw WatermarkLibraryError.invalidImage(source.lastPathComponent) }
        let ext = source.pathExtension
        guard LibraryImageFile.accepts(source) else { throw WatermarkLibraryError.invalidImage(source.lastPathComponent) }
        var n = 1
        while true {
            let base = n == 1 ? stem : "\(stem) \(n)"
            let destination = parent.appendingPathComponent(base + "." + ext)
            var info = stat()
            if lstat(destination.path, &info) != 0 {
                guard errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
                try fm.copyItem(at: source, to: destination)
                return destination
            }
            if info.st_mode & S_IFMT == S_IFREG, fm.contentsEqual(atPath: source.path, andPath: destination.path) {
                return destination
            }
            n += 1
        }
    }

    static func prepare(_ root: URL, from source: URL? = nil, legacy: Bool = false) throws -> Snapshot {
        try requireFolder(root, create: true)
        guard FileManager.default.isWritableFile(atPath: root.path) else { throw CocoaError(.fileWriteNoPermission) }
        let existing = try load(root)
        guard let source else {
            if !FileManager.default.fileExists(atPath: index(root).path) { try write(existing.items, in: root) }
            return existing
        }
        try LibraryLocation.check(root, separateFrom: [source])
        try requireFolder(source)
        let originals: [WatermarkLibraryItem]
        if legacy {
            originals = try read(source.appendingPathComponent("index.json"), version: 1)
        } else {
            let snapshot = try snapshot(source)
            for name in snapshot.folders { _ = try folder(name, in: root, create: true) }
            originals = snapshot.items
        }
        var transfer = existing.items
        for item in originals {
            let dir = try folder(item.folder, in: source)
            let file = dir.appendingPathComponent((item.fileName as NSString).lastPathComponent)
            let parent = try folder(item.folder, in: root, create: true)
            let stem = legacy ? cleanName(item.name, fallback: item.id.uuidString) : file.deletingPathExtension().lastPathComponent
            let target = try copy(file, into: parent, stem: stem)
            let path = item.folder.isEmpty ? target.lastPathComponent : item.folder + "/" + target.lastPathComponent
            var row = item
            row.fileName = path
            row.fileID = nil
            row.revision = nil
            if let match = transfer.firstIndex(where: { $0.fileName == path }) {
                if transfer[match].id == item.id { continue }
                if !transfer[match].note.isEmpty { row.note = transfer[match].note }
                transfer.remove(at: match)
            }
            if let conflict = transfer.firstIndex(where: { $0.id == item.id }) { transfer[conflict].id = UUID() }
            transfer.append(row)
        }
        let result = try scan(root, previous: transfer)
        guard Set(originals.map(\.id)).isSubset(of: Set(result.items.map(\.id))) else {
            throw WatermarkLibraryError.fileOperation("有水印未能完整复制，原库仍保留。")
        }
        try write(result.items, in: root)
        return result
    }
}
