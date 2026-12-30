import Combine
import Darwin
import Foundation
import SwiftUI

/// Never reinterpret a previous preference as the new storage destination.
/// The old library is read only while importing it into the managed folders.
nonisolated struct ManagedLibraryMigration {
    let root: URL
    let previousParent: URL
    let legacyProjects: URL?
    let defaults: UserDefaults
    let previousDefaults: UserDefaults

    static func current() -> Self {
        let preview = LibraryEnvironment.isPreview
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        return Self(root: LibraryEnvironment.libraryParent,
                    previousParent: preview ? pictures.appendingPathComponent("AoiStitcher 空库体验/Build14") : pictures,
                    legacyProjects: preview ? nil : ProjectLibraryStore.legacyProjectsDirectory,
                    defaults: .standard,
                    previousDefaults: preview ? UserDefaults(suiteName: "polo-aoi.AoiStitcher.Preview-b14")! : .standard)
    }

    func prepare() throws -> [String] {
        let fm = FileManager.default
        try Self.ensureDirectory(root)
        try Self.ensureDirectory(LibraryLocation.projects.destination(under: root))
        let standard = root.appendingPathComponent("Assets", isDirectory: true)
        let saved = AssetLocation.stored(in: defaults)
        let active = saved?.url ?? standard
        if saved == nil {
            try Self.ensureDirectory(standard)
            for kind in [LibraryLocation.papers, .watermarks] {
                try Self.ensureDirectory(kind.destination(under: root))
            }
        }
        var pending: [String] = []
        let oldPapers = oldURL(PaperLibraryLocation.preferenceKey)
            ?? previousParent.appendingPathComponent("AoiStitcher 底图", isDirectory: true)
        let oldProjects = oldURL(AppPreferences.projectRootKey)
            ?? previousParent.appendingPathComponent("AoiStitcher 项目", isDirectory: true)
        let markName = oldPapers.lastPathComponent == "AoiStitcher 底图" || oldPapers.lastPathComponent == "aoi水印素材"
            ? "AoiStitcher 水印" : "aoi水印素材"
        let oldMarks = oldURL(WatermarkLocation.key)
            ?? oldPapers.deletingLastPathComponent().appendingPathComponent(markName, isDirectory: true)

        func migrate(_ kind: LibraryLocation, from source: URL, explicit: Bool,
                     transfer: (URL, URL) throws -> Void) {
            let target = kind == .projects ? kind.destination(under: root)
                : active.appendingPathComponent(kind.destination(under: root).lastPathComponent, isDirectory: true)
            let marker = target.appendingPathComponent(".managed-v1")
            guard !fm.fileExists(atPath: marker.path) else { return }
            do {
                if source.standardizedFileURL.path != target.standardizedFileURL.path {
                    var info = stat()
                    if lstat(source.path, &info) == 0 {
                        guard info.st_mode & S_IFMT == S_IFDIR, LibraryLocation.available(source) else {
                            throw LibraryLocation.LocationError.invalidFolder
                        }
                        try LibraryLocation.check(target, separateFrom: [source])
                        try transfer(source, target)
                    } else if errno != ENOENT {
                        throw CocoaError(.fileReadNoPermission)
                    } else if explicit {
                        throw CocoaError(.fileReadNoSuchFile)
                    }
                }
                if kind == .projects, let legacyProjects, LibraryLocation.available(legacyProjects),
                   legacyProjects.standardizedFileURL.path != source.standardizedFileURL.path {
                    try Self.copyProjects(from: legacyProjects, to: target)
                }
                try Data().write(to: marker, options: .atomic)
            } catch {
                pending.append("\(kind.rawValue)：\(source.lastPathComponent)（\(error.localizedDescription)）")
            }
        }
        migrate(.projects, from: oldProjects, explicit: oldURL(AppPreferences.projectRootKey) != nil,
                transfer: Self.copyProjects)
        // An unavailable configured library is not a new installation.
        if let saved, !saved.online { return pending }
        let v15Papers = root.appendingPathComponent("Papers", isDirectory: true)
        let v15Marks = root.appendingPathComponent("Watermarks", isDirectory: true)
        let hasPapers = fm.fileExists(atPath: v15Papers.appendingPathComponent(".managed-v1").path)
        let hasMarks = fm.fileExists(atPath: v15Marks.appendingPathComponent(".managed-v1").path)
        migrate(.papers, from: hasPapers ? v15Papers : oldPapers, explicit: hasPapers || oldURL(PaperLibraryLocation.preferenceKey) != nil) { source, target in
            try PaperLibraryStore.copyLibrary(from: source, to: target)
            if hasPapers {
                AssetTransfer.copyPreferences(source, target, defaults: defaults)
                return
            }
            for context in [PaperRecentContext.freeCanvas, .gridCollage] {
                let ids = PaperRecentHistory.ids(for: context, root: source, defaults: previousDefaults)
                if PaperRecentHistory.ids(for: context, root: target, defaults: defaults).isEmpty {
                    for id in ids.reversed() { PaperRecentHistory.record(id, for: context, root: target, defaults: defaults) }
                }
            }
        }
        migrate(.watermarks, from: hasMarks ? v15Marks : oldMarks, explicit: hasMarks || oldURL(WatermarkLocation.key) != nil) { source, target in
            _ = try WatermarkFolder.prepare(target, from: source)
        }
        if saved == nil {
            let location = AssetLocation(url: standard, id: UUID())
            try Data(location.id.uuidString.utf8).write(to: standard.appendingPathComponent(AssetLocation.marker), options: .atomic)
            try AssetTransfer.register(location, defaults: defaults)
        }
        return pending
    }

    private func oldURL(_ key: String) -> URL? {
        guard let path = previousDefaults.string(forKey: key), path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try LibraryLocation.check(url, separateFrom: [])
    }

    /// Publish complete projects by rename. Skip obsolete thumbnails and never
    /// dereference sourcePath. Only copy legacy files actually used by metadata.
    static func copyProjects(from source: URL, to target: URL) throws {
        let fm = FileManager.default
        try LibraryLocation.check(target, separateFrom: [source])
        let entries = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                options: .skipsHiddenFiles)
        var failure: Error?
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let final = target.appendingPathComponent(id.uuidString, isDirectory: true)
            if fm.fileExists(atPath: final.path) { continue }
            do {
                let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let staging = target.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) } }
                var copies = Set<String>()
                var valid = false
                for name in ["project.json", "project.unsaved.json"] {
                    let file = entry.appendingPathComponent(name)
                    guard fm.fileExists(atPath: file.path) else { continue }
                    guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let data = try Data(contentsOf: file)
                    if let document = try? JSONDecoder().decode(ProjectDocument.self, from: data),
                       (try? ProjectLibraryStore.validate(document, expectedID: id)) != nil {
                        valid = true
                        copies.formUnion(document.assets.filter { !$0.isReference }.map(\.fileName))
                    }
                    try data.write(to: staging.appendingPathComponent(name))
                }
                guard valid else { throw CocoaError(.fileReadCorruptFile) }
                let originals = entry.appendingPathComponent("Originals")
                if !copies.isEmpty {
                    try LibraryLocation.check(originals, separateFrom: [])
                    let output = staging.appendingPathComponent("Originals")
                    try fm.createDirectory(at: output, withIntermediateDirectories: false)
                    for name in copies {
                        let image = originals.appendingPathComponent(name)
                        let attributes = try image.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        try fm.copyItem(at: image, to: output.appendingPathComponent(name))
                    }
                }
                try fm.moveItem(at: staging, to: final)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}

/// Both scenes wait for the same background import before creating their stores.
@MainActor final class LibraryStartup: ObservableObject {
    @Published var ready = false
    @Published var notice: String?
    @Published var canContinue = false
    private var running = false

    func prepare() async {
        guard !ready, !running else { return }
        running = true
        notice = nil
        canContinue = false
        defer { running = false }
        do {
            let pending = try await Task.detached(priority: .userInitiated) {
                try ManagedLibraryMigration.current().prepare()
            }.value
            if pending.isEmpty {
                ready = true
            } else {
                notice = "以下旧资料暂时无法导入，原文件已保留。请连接原磁盘或检查权限。下次启动会重试。\n"
                    + pending.joined(separator: "\n")
                canContinue = true
            }
        } catch {
            notice = "无法准备资料库，请检查磁盘空间和访问权限。\n\(error.localizedDescription)"
        }
    }
}

struct LibraryLaunchView<Content: View>: View {
    @ObservedObject var startup: LibraryStartup
    @ViewBuilder var content: () -> Content

    var body: some View {
        if startup.ready {
            content()
        } else {
            VStack(spacing: 16) {
                if let message = startup.notice {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if startup.canContinue { Button("暂时跳过") { startup.ready = true } }
                        Button("重试") { Task { await startup.prepare() } }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView("正在准备资料库…")
                }
            }
            .padding(30).frame(minWidth: 460, minHeight: 200)
            .task { await startup.prepare() }
        }
    }
}
