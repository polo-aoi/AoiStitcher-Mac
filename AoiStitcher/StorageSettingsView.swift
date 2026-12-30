import SwiftUI
import AppKit

struct StorageSettingsView: View {
    let activeProjectRoot: URL
    let defaults: UserDefaults
    @ObservedObject var papers: PaperLibraryStore
    @ObservedObject var watermarks: WatermarkLibraryStore

    @ObservedObject private var move = AssetManagement.shared
    private var assetRoot: URL { papers.directory.deletingLastPathComponent() }
    private var atDefault: Bool {
        assetRoot.path == activeProjectRoot.deletingLastPathComponent().appendingPathComponent("Assets").path
    }
    private func startMove(restore: Bool = false) {
        move.begin(restore: restore, papers: papers, marks: watermarks, projects: activeProjectRoot,
                   cache: cache.root, defaults: defaults)
    }
    @AppStorage(PreviewCache.limitKey) private var limitMB = PreviewCache.defaultMB
    @State private var projectsUsage: LibraryStorage.Usage?
    @State private var papersUsage: LibraryStorage.Usage?
    @State private var watermarksUsage: LibraryStorage.Usage?
    @State private var previewUsage: LibraryStorage.Usage?
    @State private var error: String?
    @State private var measuring = true
    @State private var confirmingCleanup = false
    @State private var clearing = false
    @State private var cleanupResult: String?
    @State private var refreshID = UUID()

    private var cache: PreviewCache {
        if activeProjectRoot.path == AppPreferences.defaultProjectRoot.path { return .shared }
        return PreviewCache(root: activeProjectRoot.deletingLastPathComponent().appendingPathComponent("Previews"),
                            projects: activeProjectRoot, defaults: defaults)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard(spacing: 9) {
                HStack {
                    Text("素材库").font(.headline)
                    Button { refreshID = UUID() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(SettingsLink()).controlSize(.small).disabled(measuring)
                        .help("重新统计占用空间").accessibilityLabel("重新统计占用空间")
                    Spacer()
                    if move.disconnected {
                        Button("重新连接") { move.reconnect() }.buttonStyle(SettingsLink())
                    } else if let fraction = move.fraction {
                        ProgressView(value: fraction).frame(width: 110)
                        Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        Button("取消") { move.cancel() }.buttonStyle(SettingsLink()).disabled(fraction >= 1)
                    } else {
                        if !atDefault {
                            Button("恢复默认位置…") { startMove(restore: true) }.buttonStyle(SettingsLink())
                        }
                        Button("迁移素材库…") { startMove() }.buttonStyle(SettingsLink()).disabled(papers.isBusy)
                    }
                }
                HStack(spacing: 10) {
                    Text("当前位置").foregroundStyle(.secondary)
                    Text(atDefault ? "软件默认位置" : (assetRoot.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(assetRoot.path)
                    Spacer()
                    if move.disconnected { Text("暂时不可用").foregroundStyle(AppPalette.danger) }
                    else {
                        Button { NSWorkspace.shared.open(assetRoot) } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(.appToolbar).help("在访达中打开素材库").accessibilityLabel("在访达中打开素材库")
                    }
                }.font(.callout)
                Divider()
                libraryRow(.papers, url: papers.directory, usage: papersUsage, icon: "square.stack.3d.up")
                Divider()
                libraryRow(.watermarks, url: watermarks.directory, usage: watermarksUsage, icon: "seal")
                Text("纸张和水印默认保存在系统盘，可一起迁移到外置硬盘节省空间。").settingsNote()
                if let error = watermarks.loadError, !move.disconnected { Text(error).settingsNote().foregroundStyle(AppPalette.danger) }
            }
            SettingsCard(spacing: 6) {
                libraryRow(.projects, url: activeProjectRoot, usage: projectsUsage, icon: "folder")
                Text("项目只记录摄影原片的位置，不复制原片。").settingsNote()
            }
            SettingsCard(spacing: 8) {
                HStack {
                    rowTitle("预览缓存", icon: "photo.stack")
                    Spacer()
                    usageLabel(previewUsage)
                }
                HStack {
                    Text("磁盘缓存上限")
                    Spacer()
                    Picker("磁盘缓存上限", selection: $limitMB) {
                        ForEach(PreviewCache.choices, id: \.self) { mb in
                            Text(mb == 0 ? "仅用内存" : mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB").tag(mb)
                        }
                    }
                    .labelsHidden().frame(width: 122)
                }
                Text(limitMB == 0 ? "不再写入磁盘缓存。重新打开项目时，将从原片生成预览。"
                     : "缓存可加快浏览和打开项目。照片多时可调高上限。达到上限后自动清理可重建的旧预览，不影响原片和导出画质。").settingsNote()
                Divider()
                cacheRow
            }
        }
        .disabled(clearing)
        .task(id: refreshID) {
            measuring = true
            cleanupResult = nil
            let disk = cache
            let usage = try? await LibraryStorage.shared.previews(disk)
            guard !Task.isCancelled else { return }
            previewUsage = usage
            let projects = try? await LibraryStorage.shared.measure(at: activeProjectRoot)
            guard !Task.isCancelled else { return }
            projectsUsage = projects
            let paperFiles = try? await LibraryStorage.shared.measure(at: papers.directory)
            guard !Task.isCancelled else { return }
            papersUsage = paperFiles
            let marks = try? await LibraryStorage.shared.measure(at: watermarks.directory)
            guard !Task.isCancelled else { return }
            watermarksUsage = marks
            measuring = false
        }
        .onChange(of: limitMB) { _, _ in
            Task {
                await LibraryStorage.shared.enforceLimit(cache: cache)
                refreshID = UUID()
            }
        }
        .onChange(of: move.problem) { _, message in
            if let message { error = message; move.problem = nil }
        }
        .onChange(of: move.disconnected) { _, _ in refreshID = UUID() }
        .onChange(of: papers.directory) { _, _ in refreshID = UUID() }
        .onChange(of: watermarks.generation) { refreshID = UUID() }
        .onChange(of: papers.items) { refreshID = UUID() }
        .alert("存储管理", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func rowTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18, height: 18)
            Text(title)
        }.font(.headline)
    }

    private func libraryRow(_ kind: LibraryLocation, url: URL, usage: LibraryStorage.Usage?, icon: String) -> some View {
        HStack(spacing: 12) {
            rowTitle(kind.rawValue, icon: icon)
            Spacer()
            usageLabel(usage)
            Button {
                if !NSWorkspace.shared.open(url) { error = "无法打开目录，请检查文件夹访问权限。" }
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.appToolbar).disabled(!LibraryLocation.available(url) || (kind != .projects && move.disconnected))
            .help("在访达中打开").accessibilityLabel("在访达中打开\(kind.rawValue)")
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func usageLabel(_ usage: LibraryStorage.Usage?) -> some View {
        Group {
            if measuring { Text("正在统计…") }
            else if let usage { Text(usage.incomplete ? "已统计 \(size(usage.bytes))（部分）" : size(usage.bytes)) }
            else { Text("无法统计") }
        }
        .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
    }

    private var cacheRow: some View {
        let bytes = previewUsage?.clearable ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("可清理").foregroundStyle(.secondary)
                Text(measuring || previewUsage == nil ? "—" : size(bytes)).monospacedDigit()
                Spacer()
                if clearing { ProgressView().controlSize(.small) }
                Button(clearing ? "正在清理…" : "清除缓存…") { confirmingCleanup = true }
                    .buttonStyle(SettingsLink()).disabled(measuring || bytes == 0)
                    .alert("清除预览缓存？", isPresented: $confirmingCleanup) {
                        Button("取消", role: .cancel) {}
                        Button("清除缓存", role: .destructive) { clearPreviews() }
                    } message: {
                        Text("预计可清理 \(size(bytes))。仅清理可重建的预览，保留原片、项目、分组、纸张和水印。")
                    }
            }.font(.callout)
            if let cleanupResult { Label(cleanupResult, systemImage: "checkmark.circle").settingsNote() }
            if previewUsage?.retained == true && !measuring {
                Text("部分原片或项目暂时不可用，对应预览将保留，缓存可能超过上限。").settingsNote()
            }
        }
    }

    private func clearPreviews() {
        guard !clearing, !measuring, (previewUsage?.clearable ?? 0) > 0 else { return }
        clearing = true
        cleanupResult = nil
        Task {
            defer { clearing = false }
            do {
                let result = try await LibraryStorage.shared.previews(cache, clear: true)
                previewUsage = result
                cleanupResult = result.removed > 0 ? "已清理 \(size(result.removed)) 预览缓存" : "本次没有清理缓存"
                if result.failed > 0 { error = "有 \(result.failed) 个缓存文件未能清理，请检查文件权限后重试。" }
            } catch {
                previewUsage = nil
                self.error = "无法清理预览缓存，请确认资料库仍可访问。"
            }
        }
    }
}
