import Foundation
import Darwin
import ImageIO

/// Serialize scans and cleanup off the main actor. Never traverse links or
/// external photo references when measuring the managed directories.
actor LibraryStorage {
    static let shared = LibraryStorage()

    nonisolated struct Usage: Sendable {
        var bytes: Int64 = 0
        var clearable: Int64 = 0
        var retained = false
        var incomplete = false
        var removed: Int64 = 0
        var failed = 0
    }

    func enforceLimit(cache: PreviewCache = .shared) {
        try? cache.enforceLimit()
    }

    func previews(_ cache: PreviewCache, clear: Bool = false) throws -> Usage {
        try cache.inspect(clear: clear)
    }

    func measure(at root: URL) throws -> Usage {
        let manager = FileManager.default
        guard LibraryLocation.available(root),
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw CocoaError(.fileReadUnknown) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                         .fileAllocatedSizeKey, .fileSizeKey, .linkCountKey]
        var partial = false
        guard let files = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                             errorHandler: { _, _ in partial = true; return true })
        else { throw CocoaError(.fileReadUnknown) }
        var result = Usage()
        var linked = Set<AnyHashable>()
        for case let file as URL in files {
            try Task.checkCancellation()
            guard let values = try? file.resourceValues(forKeys: keys) else { partial = true; continue }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let sharedFile = (values.linkCount ?? 1) > 1
            if sharedFile, let id = try? file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? AnyHashable,
               !linked.insert(id).inserted { continue }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            result.bytes += size
        }
        result.incomplete = partial
        return result
    }

    nonisolated static func canRebuild(from source: URL, checkImage: Bool) -> Bool {
        guard FileManager.default.isReadableFile(atPath: source.path),
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return false }
        // Measuring needs only file attributes. Before removing the last preview,
        // check that ImageIO can still read the original's image header.
        guard checkImage else { return true }
        guard let image = CGImageSourceCreateWithURL(source as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return CGImageSourceGetCount(image) > 0 && CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil
    }
}
