import Foundation

nonisolated enum LibraryLocation: String, CaseIterable {
    case projects = "项目库", papers = "纸张库", watermarks = "水印库"

    func destination(under parent: URL) -> URL {
        let name: String
        switch self {
        case .projects: name = AppPreferences.defaultProjectRootName
        case .papers: name = PaperLibraryLocation.defaultRoot.lastPathComponent
        case .watermarks: name = WatermarkLocation.directory.lastPathComponent
        }
        let base = self == .projects ? parent : parent.appendingPathComponent("Assets", isDirectory: true)
        return base.appendingPathComponent(name, isDirectory: true)
    }

    enum LocationError: LocalizedError {
        case overlap, invalidFolder, symbolicLink
        var errorDescription: String? {
            switch self {
            case .overlap: "原资料库与新目录重叠，已保留原资料。"
            case .invalidFolder: "该目录暂时不可用。"
            case .symbolicLink: "资料库不能使用符号链接。"
            }
        }
    }

    static func available(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue && FileManager.default.isReadableFile(atPath: url.path)
    }

    static func check(_ target: URL, separateFrom roots: [URL]) throws {
        let manager = FileManager.default
        guard target.isFileURL else { throw LocationError.invalidFolder }
        if (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw LocationError.symbolicLink
        }
        func components(_ url: URL) -> [String] {
            // Resolve the parent as well, since the leaf may not exist yet.
            let url = url.standardizedFileURL
            let resolved = manager.fileExists(atPath: url.path) ? url.resolvingSymlinksInPath()
                : url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
            return resolved.pathComponents.map { $0.lowercased() }
        }
        let path = components(target)
        for root in roots {
            let other = components(root)
            if path.starts(with: other) || other.starts(with: path) { throw LocationError.overlap }
        }
        if manager.fileExists(atPath: target.path) && !available(target) { throw LocationError.invalidFolder }
    }
}
