import Foundation
import ImageIO
import Darwin

/// All disk writes and eviction run on background workers under one lock.
/// No UI or original decoding is performed while holding the lock.
nonisolated final class PreviewCache: @unchecked Sendable {
    static let limitKey = "previewCache.limitMB.v1"
    static let defaultMB = 1000
    static let choices = [0, 256, 512, 1000, 2000, 5000, 10000]
    static let shared = PreviewCache(root: LibraryEnvironment.previewCache,
                                     projects: AppPreferences.defaultProjectRoot, defaults: .standard)

    static func forProjects(_ projects: URL, temporary: Bool = false) -> PreviewCache {
        if projects.standardizedFileURL.path == AppPreferences.defaultProjectRoot.path { return .shared }
        // Injected test stores stay under the fixture's parent. Direct collages
        // are temporary sessions and use only the existing in-memory thumbnails.
        let root = temporary ? projects.appendingPathComponent("Previews")
            : projects.deletingLastPathComponent().appendingPathComponent("Previews")
        return PreviewCache(root: root, projects: projects, limit: temporary ? 0 : 1_000_000_000)
    }

    let root: URL
    private let projects: URL
    private let defaults: UserDefaults?
    private let limit: Int64
    private let lock = NSLock()
    private var estimatedBytes: Int64?
    private var retryAfter: TimeInterval = 0

    init(root: URL, projects: URL, defaults: UserDefaults? = nil, limit: Int64 = 1_000_000_000) {
        self.root = root.standardizedFileURL
        self.projects = projects.standardizedFileURL
        self.defaults = defaults
        self.limit = limit
    }

    private var budget: Int64 {
        guard let defaults else { return limit }
        let value = defaults.object(forKey: Self.limitKey) as? Int ?? Self.defaultMB
        return Int64(Self.choices.contains(value) ? value : Self.defaultMB) * 1_000_000
    }
    var enabled: Bool { budget > 0 }
    func folder(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func realDirectory(_ directory: URL) -> Bool {
        var info = stat()
        return lstat(directory.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private func validFolder(_ folder: URL) -> Bool {
        UUID(uuidString: folder.lastPathComponent) != nil &&
            folder.deletingLastPathComponent().standardizedFileURL.path == root.path &&
            realDirectory(root.deletingLastPathComponent()) && realDirectory(root) && realDirectory(folder)
    }

    func canRead(_ folder: URL) -> Bool { enabled && validFolder(folder) }

    func markUsed(_ file: URL) {
        // Coalesce frequent hits so scrolling does not update file times every frame.
        lock.withLock {
            var info = stat()
            guard validFolder(file.deletingLastPathComponent()), lstat(file.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  Date().timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 60 else { return }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
    }

    private func createRoot() throws {
        let parent = root.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard realDirectory(parent) else { throw CocoaError(.fileReadUnknown) }
        if !realDirectory(root) { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
        guard realDirectory(root) else { throw CocoaError(.fileReadUnknown) }
    }

    private struct Entry {
        let file: URL
        let project: UUID
        let asset: UUID
        let size: Int64
        let modified: Date
    }

    private func entries() throws -> [Entry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        guard realDirectory(root.deletingLastPathComponent()), realDirectory(root) else { throw CocoaError(.fileReadUnknown) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .linkCountKey,
                                          .fileSizeKey, .fileAllocatedSizeKey, .contentModificationDateKey]
        var results: [Entry] = []
        for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: folder.lastPathComponent), validFolder(folder) else { continue }
            for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                guard let asset = ProjectThumbnailDiskCache.assetID(forPreview: file.lastPathComponent),
                      let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                      info.isSymbolicLink == false, info.linkCount == 1 else { continue }
                results.append(Entry(file: file, project: id, asset: asset,
                                     size: Int64(max(info.fileSize ?? 0, info.fileAllocatedSize ?? 0)),
                                     modified: info.contentModificationDate ?? .distantPast))
            }
        }
        return results
    }

    private func remove(_ entry: Entry) -> Bool {
        var info = stat()
        guard validFolder(entry.file.deletingLastPathComponent()), lstat(entry.file.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return false }
        return unlink(entry.file.path) == 0
    }

    func write(_ data: Data, to file: URL) {
        lock.withLock {
            let maximum = budget
            let size = (Int64(data.count) + 4095) / 4096 * 4096
            guard maximum > 0, size <= maximum,
                  ProjectThumbnailDiskCache.assetID(forPreview: file.lastPathComponent) != nil else { return }
            let parent = file.deletingLastPathComponent()
            guard parent.deletingLastPathComponent().standardizedFileURL.path == root.path,
                  UUID(uuidString: parent.lastPathComponent) != nil else { return }
            do {
                if estimatedBytes == nil { estimatedBytes = try entries().reduce(0) { $0 + $1.size } }
                if (estimatedBytes ?? 0) + size > maximum {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now >= retryAfter else { return }
                    _ = try scan(trimTo: min(maximum * 4 / 5, maximum - size))
                    guard (estimatedBytes ?? 0) + size <= maximum else {
                        retryAfter = now + 30
                        return
                    }
                }
                if !validFolder(parent) {
                    try createRoot()
                    if !realDirectory(parent) { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
                    guard validFolder(parent) else { return }
                }
                try data.write(to: file, options: .atomic)
                estimatedBytes = (estimatedBytes ?? 0) + size
            } catch { /* The decoded preview remains usable in memory. */ }
        }
    }

    func discardDeletedProject(_ id: UUID) {
        lock.withLock {
            guard !FileManager.default.fileExists(atPath: projects.appendingPathComponent(id.uuidString).path),
                  let all = try? entries() else { return }
            for entry in all where entry.project == id { _ = remove(entry) }
            estimatedBytes = nil
        }
    }

    func inspect(clear: Bool = false) throws -> LibraryStorage.Usage {
        try lock.withLock {
            if clear { retryAfter = 0 }
            return try scan(trimTo: clear ? 0 : nil)
        }
    }

    func enforceLimit() throws {
        try lock.withLock {
            retryAfter = 0
            let all = try entries()
            estimatedBytes = all.reduce(0) { $0 + $1.size }
            if (estimatedBytes ?? 0) > budget { _ = try scan(trimTo: budget, existing: all) }
        }
    }

    /// Missing projects and offline or unreadable originals are never evicted.
    private func scan(trimTo target: Int64?, existing: [Entry]? = nil) throws -> LibraryStorage.Usage {
        let all = try existing ?? entries()
        var usage = LibraryStorage.Usage()
        usage.bytes = all.reduce(0) { $0 + $1.size }
        var sources: [UUID: [UUID: URL]] = [:]
        var availability: [URL: Bool] = [:]
        let ordered = target == nil ? all : all.sorted { $0.modified < $1.modified }
        for entry in ordered {
            if let target, target > 0, usage.bytes <= target { break }
            if sources[entry.project] == nil { sources[entry.project] = originals(entry.project) }
            guard let source = sources[entry.project]?[entry.asset] else { usage.retained = true; continue }
            if availability[source] == nil {
                availability[source] = LibraryStorage.canRebuild(from: source, checkImage: target != nil)
            }
            guard availability[source] == true else { usage.retained = true; continue }
            if target == nil {
                usage.clearable += entry.size
            } else if remove(entry) {
                usage.removed += entry.size
                usage.bytes -= entry.size
            } else {
                usage.failed += 1
                usage.clearable += entry.size
            }
        }
        estimatedBytes = usage.bytes
        return usage
    }

    private func originals(_ id: UUID) -> [UUID: URL] {
        let project = projects.appendingPathComponent(id.uuidString)
        let metadata = project.appendingPathComponent("project.json")
        guard realDirectory(project), !FileManager.default.fileExists(atPath: project.appendingPathComponent("project.unsaved.json").path),
              (try? metadata.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let data = try? Data(contentsOf: metadata),
              let document = try? JSONDecoder().decode(ProjectDocument.self, from: data),
              (try? ProjectLibraryStore.validate(document, expectedID: id)) != nil else { return [:] }
        var urls: [UUID: URL] = [:]
        for asset in document.assets {
            if asset.isReference {
                if let path = asset.sourcePath, path.hasPrefix("/") { urls[asset.id] = URL(fileURLWithPath: path) }
            } else {
                urls[asset.id] = project.appendingPathComponent("Originals").appendingPathComponent(asset.fileName)
            }
        }
        return urls
    }
}
