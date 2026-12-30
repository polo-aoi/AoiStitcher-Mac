import AppKit
import SwiftUI

/// Use the same decision for Home, the main window's close button and Quit.
/// Project metadata can be saved independently of the three in-memory layouts.
enum WorkspaceExitState: Equatable {
    case ready, busy, confirm

    init(library: ProjectLibraryStore?, bridge: ProjectEditorBridge?,
         hasOpenDialog: Bool = false, paperBusy: Bool = false) {
        if hasOpenDialog || paperBusy || library?.isImporting == true || library?.isRepairing == true
            || library?.duplicateImportRequest != nil || (bridge?.activeExportCount ?? 0) > 0
            || bridge?.request != nil || bridge?.statuses.values.contains(where: \.isBusy) == true {
            self = .busy
        } else if bridge?.statuses.values.contains(where: \.hasUnexportedChanges) == true
                    || (library?.isTemporarySession == true && library?.currentProject?.activeAssets.isEmpty == false) {
            self = .confirm
        } else {
            self = .ready
        }
    }

    func allowsExit(save: () -> Bool, confirm: () -> Bool, showBusy: () -> Void) -> Bool {
        guard self != .busy else { showBusy(); return false }
        guard save() else { return false }
        return self == .ready || confirm()
    }
}

@MainActor final class ProjectLibraryLifecycle: NSObject, NSApplicationDelegate {
    static var library: ProjectLibraryStore?
    static weak var bridge: ProjectEditorBridge?
    static weak var mainWindow: NSWindow?
    static weak var settingsGuard: WindowCloseGuard.Anchor?
    private static var isCheckingExit = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.requestExit(quitting: true) ? .terminateNow : .terminateCancel
    }

    static func requestExit(quitting: Bool) -> Bool {
        guard !isCheckingExit else { return false }
        isCheckingExit = true
        defer { isCheckingExit = false }
        let state = WorkspaceExitState(library: library, bridge: bridge,
                                       hasOpenDialog: mainWindow?.attachedSheet != nil,
                                       paperBusy: PaperLibraryStore.activeSharedStore?.isBusy == true)
        let workspaceReady = state.allowsExit(save: {
            library?.flushPendingSaves() ?? true
        }, confirm: {
            let alert = NSAlert()
            alert.messageText = quitting ? "退出 AoiStitcher？" : "关闭拼图窗口？"
            alert.informativeText = library?.isTemporarySession == true
                ? "本次拼图、临时素材和照片组将被清空。原始照片会保留，请先导出需要保留的作品。"
                : "还有未导出的拼图。项目素材和分组已保存，当前排版关闭后无法恢复。"
            alert.addButton(withTitle: "继续编辑").keyEquivalent = "\r"
            alert.addButton(withTitle: quitting ? "放弃并退出" : "放弃并关闭").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }, showBusy: {
            let alert = NSAlert()
            alert.messageText = "请先完成当前操作"
            alert.informativeText = "请先处理已打开的对话框，或等导入、导出和文件操作完成后再试。"
            alert.addButton(withTitle: "好")
            alert.runModal()
        })
        guard workspaceReady else { return false }
        if quitting, let settingsGuard, settingsGuard.window?.isVisible == true {
            return settingsGuard.permitsQuit()
        }
        return true
    }
}

/// macOS 14 has no SwiftUI window dismissal confirmation. Interpose only on
/// this window's close request, forwarding every other callback to SwiftUI.
struct WindowCloseGuard: NSViewRepresentable {
    enum Role {
        case main
        case settings(hasDraft: Bool, discard: () -> Void)
    }

    var role: Role = .main

    final class Delegate: NSObject, NSWindowDelegate {
        nonisolated(unsafe) weak var original: NSWindowDelegate?
        let allowClose: () -> Bool

        init(allowClose: @escaping () -> Bool) {
            self.allowClose = allowClose
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard allowClose() else { return false }
            return original?.windowShouldClose?(sender) ?? true
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            if let original, original.responds(to: selector) { return original }
            return super.forwardingTarget(for: selector)
        }
    }

    final class Anchor: NSView {
        var role: Role = .main
        lazy var proxy = Delegate { [weak self] in self?.permitsClose() ?? true }
        private weak var installedWindow: NSWindow?

        // Ask about the settings draft only after the workspace can safely exit.
        // Do not clear it until the user has confirmed closing the settings window.
        func permitsQuit() -> Bool {
            guard case .settings(true, _) = role else { return true }
            let alert = NSAlert()
            alert.messageText = "放弃未保存的导出修改？"
            alert.informativeText = "上次保存的导出设置仍会保留。"
            alert.addButton(withTitle: "继续编辑").keyEquivalent = "\r"
            alert.addButton(withTitle: "放弃修改").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }

        private func permitsClose() -> Bool {
            switch role {
            case .main: return ProjectLibraryLifecycle.requestExit(quitting: false)
            case .settings(let hasDraft, let discard):
                guard permitsQuit() else { return false }
                if hasDraft { discard() }
                return true
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if installedWindow !== window { detach() }
            install()
        }

        func install() {
            guard let window, window.delegate !== proxy else { return }
            proxy.original = window.delegate
            window.delegate = proxy
            installedWindow = window
            switch role {
            case .main: ProjectLibraryLifecycle.mainWindow = window
            case .settings: ProjectLibraryLifecycle.settingsGuard = self
            }
        }

        func detach() {
            if let installedWindow, installedWindow.delegate === proxy {
                installedWindow.delegate = proxy.original
            }
            if ProjectLibraryLifecycle.mainWindow === installedWindow {
                ProjectLibraryLifecycle.mainWindow = nil
            }
            if ProjectLibraryLifecycle.settingsGuard === self {
                ProjectLibraryLifecycle.settingsGuard = nil
            }
            installedWindow = nil
            proxy.original = nil
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.role = role
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) {
        view.role = role
        view.install()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }
}
