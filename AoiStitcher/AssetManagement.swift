import AppKit
import Combine
import SwiftUI

/// Shared by all settings pages so switching tabs cannot orphan a copy job.
@MainActor final class AssetManagement: ObservableObject {
    static let shared = AssetManagement()
    @Published private(set) var fraction: Double?
    @Published private(set) var disconnected = false
    @Published var prompt = false
    @Published var problem: String?
    private var worker: Task<AssetTransfer.Receipt, Error>?
    private var generation = UUID()

    func checkConnection() async {
        while !Task.isCancelled {
            if fraction == nil, let location = AssetLocation.stored() {
                let available = await Task.detached(priority: .utility) { location.online }.value
                guard !Task.isCancelled else { return }
                if location == AssetLocation.stored(), fraction == nil, disconnected == available {
                    disconnected = !available
                    prompt = !available
                    if available {
                        PaperLibraryStore.shared.activate(location.url)
                        WatermarkLibraryStore.shared.activate(location.url)
                    }
                }
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func reconnect() {
        guard let current = AssetLocation.stored(), current.online else {
            disconnected = true
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                if disconnected { prompt = true }
            }
            return
        }
        disconnected = false
        prompt = false
        PaperLibraryStore.shared.activate(current.url)
        WatermarkLibraryStore.shared.activate(current.url)
    }

    static func destinationPanel() -> NSOpenPanel {
        let panel = AppFilePanels.open(title: "迁移素材库", prompt: "选择位置",
            message: "软件将在所选位置新建「\(AssetLocation.folderName)」。如需节省系统盘空间，请选择外置磁盘。")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        return panel
    }

    func cancel() { worker?.cancel() }

    func begin(restore: Bool, papers: PaperLibraryStore, marks: WatermarkLibraryStore,
               projects: URL, cache: URL, defaults: UserDefaults) {
        guard fraction == nil, !papers.isBusy, let old = AssetLocation.stored(in: defaults), old.online,
              papers.directory.deletingLastPathComponent().path == old.url.path,
              marks.directory.deletingLastPathComponent().path == old.url.path else {
            problem = "素材库忙碌或暂时不可用，请稍后重试。"
            return
        }
        let standard = projects.deletingLastPathComponent().appendingPathComponent("Assets", isDirectory: true)
        let target: URL
        if restore { target = standard }
        else {
            let panel = Self.destinationPanel()
            guard panel.runModal() == .OK, let parent = panel.url else { return }
            target = parent.appendingPathComponent(AssetLocation.folderName, isDirectory: true)
        }
        let confirmation = NSAlert()
        confirmation.messageText = restore ? "恢复素材库到默认位置？" : "迁移纸张库和水印库？"
        confirmation.informativeText = "目标位置\n\(target.path)\n\n复制并校验成功后才会切换。项目和摄影原片保持原位。"
        if restore && FileManager.default.fileExists(atPath: target.path) {
            confirmation.informativeText += "\n已有的旧默认库将另存为备份。"
        }
        confirmation.addButton(withTitle: "开始迁移")
        confirmation.addButton(withTitle: "取消")
        guard confirmation.runModal() == .alertFirstButtonReturn, !papers.isBusy, fraction == nil else { return }
        papers.transferring = true
        marks.transferring = true
        fraction = 0
        let jobID = UUID()
        generation = jobID
        let job = Task.detached(priority: .userInitiated) {
            try AssetTransfer.migrate(old, to: target, standard: standard, projects: projects, cache: cache,
                                      defaults: defaults) { value in
                Task { @MainActor in
                    if self.generation == jobID, let current = self.fraction { self.fraction = max(current, value) }
                }
            }
        }
        worker = job
        Task {
            defer {
                worker = nil
                fraction = nil
                papers.transferring = false
                marks.transferring = false
            }
            do {
                let receipt = try await job.value
                papers.activate(target)
                marks.activate(target)
                guard marks.loadError == nil, papers.message == nil, receipt.new.online else {
                    problem = "新库暂时无法读取，原库已保留。请检查磁盘连接。"
                    return
                }
                let done = NSAlert()
                done.messageText = "迁移完成，是否清理原素材库？"
                done.informativeText = "已切换到 \(target.path)\n\n原库位于 \(old.url.path)。移到废纸篓后，清倒废纸篓才会释放空间。"
                if let backup = receipt.backup { done.informativeText += "\n上一次的默认库已保留在 \(backup.path)。" }
                done.addButton(withTitle: "保留原库")
                done.addButton(withTitle: "移到废纸篓").hasDestructiveAction = true
                if done.runModal() == .alertSecondButtonReturn {
                    do {
                        try await Task.detached { try AssetTransfer.trashOld(receipt, defaults: defaults) }.value
                    } catch { problem = "迁移已完成，原库未清理。\n\(error.localizedDescription)" }
                }
            } catch is CancellationError { problem = "迁移已取消，仍使用原素材库。" }
            catch { problem = "无法完成迁移，原素材库已保留。\n\(error.localizedDescription)" }
        }
    }
}

struct AssetConnectionNotice: ViewModifier {
    @ObservedObject private var management = AssetManagement.shared
    func body(content: Content) -> some View {
        content.task { await management.checkConnection() }
            .alert("素材库暂时不可用", isPresented: $management.prompt) {
                Button("重新连接") { management.reconnect() }
                Button("稍后处理", role: .cancel) {}
            } message: {
                Text("未能找到当前素材库，请检查外置硬盘是否已连接。您仍然可以继续使用其他拼图功能。")
            }
    }
}
