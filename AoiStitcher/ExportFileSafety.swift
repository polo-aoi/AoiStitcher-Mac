import Foundation
import Darwin

/// Cheap file identity for previews. stat() follows links and bypasses cached URL resource values.
nonisolated struct SourceFileRevision: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let bytes: off_t
    private let modifiedSeconds: Int
    private let modifiedNanos: Int

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanos = info.st_mtimespec.tv_nsec
    }

    func identifiesSameFile(as other: Self) -> Bool {
        device == other.device && inode == other.inode
    }

    func validate(_ url: URL) throws {
        guard self == SourceFileRevision(url) else {
            throw ExportFileError.changedSource(url.lastPathComponent)
        }
    }
}

nonisolated enum ExportFileError: LocalizedError {
    case protectedSource(String)
    case changedSource(String)

    var errorDescription: String? {
        switch self {
        case .protectedSource(let name):
            return "“\(name)”是当前使用的原文件。为保护原图，请换一个文件名或保存位置。"
        case .changedSource(let name):
            return "“\(name)”已被更改、移动或删除。为保证成品与预览一致，请重新选择这张图片后再试。"
        }
    }
}

nonisolated enum ExportFileSafety {
    static func write(_ data: Data, to destination: URL, protecting inputs: [URL]) throws {
        try validate(destination: destination, inputs: inputs)
        try data.write(to: destination, options: .atomic)
    }

    static func validate(destination: URL, inputs: [URL]) throws {
        let path = destination.standardizedFileURL.resolvingSymlinksInPath().path
        let revision = SourceFileRevision(destination)
        for source in inputs where source.isFileURL {
            let sameFile = revision.flatMap { SourceFileRevision(source)?.identifiesSameFile(as: $0) } ?? false
            if sameFile || source.standardizedFileURL.resolvingSymlinksInPath().path == path {
                throw ExportFileError.protectedSource(source.lastPathComponent)
            }
        }
    }
}
