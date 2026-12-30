import SwiftUI
import AppKit

enum EditorStyle {
    static let sidebarWidth: CGFloat = 304
    static let padding: CGFloat = 16
}

struct SelectedImageToolbarChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .foregroundStyle(AppPalette.text)
            .padding(.horizontal, 5)
            .frame(height: 36)
            .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: AppPalette.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(AppPalette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
    }
}

struct SelectedImageToolbarButton: View {
    let symbol: String
    let title: String
    let hint: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 18, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.appToolbar)
        .controlSize(.small)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .background { SelectedImageToolbarHint(text: hint) }
    }
}

/// Each button contributes just its live bounds and text. One window-level monitor
/// routes every move, including jumps directly from one button to another.
private struct SelectedImageToolbarHint: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> ToolbarHintAnchor { ToolbarHintAnchor() }

    func updateNSView(_ view: ToolbarHintAnchor, context: Context) {
        view.hint = context.environment.isEnabled ? text : nil
    }

    static func dismantleNSView(_ view: ToolbarHintAnchor, coordinator: ()) { view.hint = nil }
}

final class ToolbarHintAnchor: NSView {
    private var presenter: ToolbarHintPresenter?
    var hint: String? {
        didSet {
            guard hint != oldValue else { return }
            updateRegistration()
            presenter?.refresh(self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateRegistration()
    }

    override func viewDidHide() {
        super.viewDidHide()
        unregister()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateRegistration()
    }

    private func updateRegistration() {
        guard let window, hint != nil, !isHiddenOrHasHiddenAncestor else {
            unregister()
            return
        }
        guard presenter?.window !== window else { return }
        unregister()
        presenter = ToolbarHintPresenter.register(self, in: window)
    }

    private func unregister() {
        presenter?.remove(self)
        presenter = nil
    }
}

/// The toolbar may live in a clipped viewport or a tightly sized NSHostingView.
/// Keep a single, non-key hint outside it and update the existing label in place.
final class ToolbarHintPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hidesOnDeactivate = true
        collectionBehavior = [.transient, .fullScreenAuxiliary]
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 6
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = AppPalette.nsSurface
        contentView?.addSubview(label)
    }

    func display(_ hint: String, at button: ToolbarHintAnchor, in window: NSWindow) {
        appearance = button.effectiveAppearance
        effectiveAppearance.performAsCurrentDrawingAppearance {
            contentView?.layer?.backgroundColor = AppPalette.nsText.cgColor
        }
        label.stringValue = hint
        label.sizeToFit()
        label.setFrameOrigin(CGPoint(x: 8, y: 5))
        let size = CGSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let area = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 6, dy: 6)
        let x = min(max(area.minX, anchor.midX - size.width / 2), area.maxX - size.width)
        let below = anchor.minY - size.height - 10
        let y = below >= area.minY ? below : anchor.maxY + 10
        setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        if parent !== window { window.addChildWindow(self, ordered: .above) }
        if !isVisible { orderFront(nil) }
    }
}

private final class ToolbarHintPresenter: NSObject {
    // The attached anchors own their presenter. Neither lookup retains a window or button.
    private static let presenters = NSMapTable<NSWindow, ToolbarHintPresenter>.weakToWeakObjects()
    private(set) weak var window: NSWindow?
    private let buttons = NSHashTable<ToolbarHintAnchor>.weakObjects()
    private weak var current: ToolbarHintAnchor?
    private var monitor: Any?
    private let previouslyAcceptedMoves: Bool
    private var panel: ToolbarHintPanel?

    static func register(_ button: ToolbarHintAnchor, in window: NSWindow) -> ToolbarHintPresenter {
        let presenter = presenters.object(forKey: window) ?? ToolbarHintPresenter(window: window)
        presenters.setObject(presenter, forKey: window)
        presenter.buttons.add(button)
        return presenter
    }

    private init(window: NSWindow) {
        self.window = window
        previouslyAcceptedMoves = window.acceptsMouseMovedEvents
        super.init()
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .mouseExited, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .magnify
        ]) { [weak self] event in
            self?.track(event)
            return event
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification,
                     NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(dismiss(_:)), name: name, object: window)
        }
    }

    func remove(_ button: ToolbarHintAnchor) {
        if current === button { hide() }
        buttons.remove(button)
        guard buttons.allObjects.isEmpty else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        if let window {
            window.acceptsMouseMovedEvents = previouslyAcceptedMoves
            Self.presenters.removeObject(forKey: window)
        }
    }

    private func track(_ event: NSEvent) {
        guard let window else { return }
        if event.type == .mouseExited {
            // SwiftUI tracking areas can send an exit after a move to the next icon.
            // Only an exit from the window itself should override the latest move.
            guard event.window === window, let content = window.contentView,
                  !content.bounds.contains(content.convert(event.locationInWindow, from: nil)) else { return }
        }
        guard event.type == .mouseMoved, event.window === window,
              window.isKeyWindow, window.attachedSheet == nil else {
            hide()
            return
        }

        let point = event.locationInWindow
        func contains(_ button: ToolbarHintAnchor) -> Bool {
            // A SwiftUI background's visibleRect may span the whole canvas.
            button.window === window && !button.isHiddenOrHasHiddenAncestor &&
                button.bounds.contains(button.convert(point, from: nil))
        }
        if let current, contains(current), panel?.isVisible == true { return }
        guard let target = buttons.allObjects.first(where: contains) else {
            hide()
            return
        }
        current = target
        refresh(target)
    }

    func refresh(_ button: ToolbarHintAnchor) {
        guard current === button, let window, let hint = button.hint else { return }
        if panel == nil { panel = ToolbarHintPanel() }
        panel?.display(hint, at: button, in: window)
    }

    @objc private func dismiss(_ notification: Notification) { hide() }

    private func hide() {
        current = nil
        guard let panel, let parent = panel.parent else { return }
        parent.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

struct SelectedImageToolbarMode: View {
    let first: String
    let second: String
    let selected: Int?
    let choose: (Int) -> Void

    var body: some View {
        AppSegmentedPicker("照片适配方式", selection: Binding(
            get: { selected },
            set: { if let value = $0 { choose(value) } }
        ), options: [AppSegment(first, value: Optional(0)), AppSegment(second, value: Optional(1))])
        .controlSize(.mini)
        .frame(width: 100, height: 28)
    }
}

enum SelectedImageToolbarPlacement {
    static func position(for imageRect: CGRect, in viewportSize: CGSize,
                         toolbarSize: CGSize, gap: CGFloat = 8) -> CGPoint {
        let halfWidth = toolbarSize.width / 2
        let minX = halfWidth + gap
        let maxX = viewportSize.width - halfWidth - gap
        let x = minX <= maxX
            ? min(max(imageRect.midX, minX), maxX)
            : viewportSize.width / 2

        let halfHeight = toolbarSize.height / 2
        let minY = halfHeight + gap
        let maxY = viewportSize.height - halfHeight - gap
        let above = imageRect.minY - halfHeight - gap
        let below = imageRect.maxY + halfHeight + gap
        let preferredY = above >= minY ? above : (below <= maxY ? below : imageRect.minY + halfHeight + gap)
        let y = minY <= maxY
            ? min(max(preferredY, minY), maxY)
            : viewportSize.height / 2

        return CGPoint(x: x, y: y)
    }
}

struct SelectedImageToolbarSizePreferenceKey: PreferenceKey {
    static var defaultValue = CGSize.zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

struct EditorSidebarHeader<Actions: View>: View {
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        HStack(spacing: 8, content: actions)
            .padding(EditorStyle.padding)
    }
}

/// Each editor owns its tab selection. Keep both scroll views alive when comparing papers.
struct EditorInspector<Adjustments: View, Papers: View>: View {
    private enum Page { case adjustments, papers }
    @State private var page: Page = LibraryEnvironment.showPaperImport ? .papers : .adjustments
    @ViewBuilder var adjustments: () -> Adjustments
    @ViewBuilder var papers: (_ visible: Bool) -> Papers

    var body: some View {
        VStack(spacing: 0) {
            AppSegmentedPicker("右侧面板", selection: $page, options: [
                AppSegment("调节", value: .adjustments, systemImage: "slider.horizontal.3"),
                AppSegment("纸张", value: .papers, systemImage: "square.stack")
            ])
            .padding(.horizontal, EditorStyle.padding)
            .padding(.bottom, 12)
            Divider()
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16, content: adjustments)
                        .padding(EditorStyle.padding)
                        .projectOverlayScrollbars()
                }
                .opacity(page == .adjustments ? 1 : 0)
                .allowsHitTesting(page == .adjustments)
                .accessibilityHidden(page != .adjustments)
                papers(page == .papers)
                    .opacity(page == .papers ? 1 : 0)
                    .allowsHitTesting(page == .papers)
                    .accessibilityHidden(page != .papers)
            }
        }
    }
}

struct EditorSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.callout.weight(.semibold))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// These controls stay available even when the library or recent list is empty.
struct EditorPaperOptions: View {
    enum Selection: Equatable {
        case unset, none, solid(NSColor), library(String)
    }
    enum Source { case button, colorPicker }

    let selection: Selection
    let identifierPrefix: String
    let choose: (NSColor?, Source) -> Void
    @State private var lastSolidColor = NSColor.white

    private var selectedColor: NSColor? {
        if case .solid(let color) = selection { return color }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { choose(nil, .button) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.slash")
                        Text("无")
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(tile(selection == .none))
                .accessibilityAddTraits(selection == .none ? .isSelected : [])
                .accessibilityIdentifier("\(identifierPrefix)-paper-none")
                .help("取消背景，保留纸张库中的原文件")

                HStack(spacing: 0) {
                    Button { choose(selectedColor ?? lastSolidColor, .button) } label: {
                        Text("纯色")
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedColor != nil ? .isSelected : [])
                    .accessibilityIdentifier("\(identifierPrefix)-paper-solid")
                    .help("应用上次选用的纯色")
                    ColorPicker("自定义纯色纸张", selection: Binding(
                        get: { Color(nsColor: selectedColor ?? lastSolidColor) },
                        set: { choose(NSColor($0), .colorPicker) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    .accessibilityLabel("自定义纯色纸张")
                    .help("点色块选色，画布实时预览")
                    .padding(.trailing, 10)
                }
                .frame(maxWidth: .infinity)
                .background(tile(selectedColor != nil))
            }
            .font(.callout.weight(.medium))
            Group {
                switch selection {
                case .unset: Text("默认白底。选择「无」可导出透明 PNG。")
                case .none: Text("PNG 保留透明区域，JPEG 使用白底。")
                case .solid: Text("点色块调整颜色，只应用于当前拼图。")
                case .library(let name): Text("当前纸张：\(name)")
                }
            }
            .font(.caption).foregroundStyle(AppPalette.secondaryText)
            .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, EditorStyle.padding)
        .padding(.vertical, 12)
        .onChange(of: selectedColor, initial: true) { _, color in
            if let color { lastSolidColor = color }
        }
    }

    private func tile(_ selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return shape.fill(selected ? Color.accentColor.opacity(0.09) : AppPalette.surface)
            .overlay { shape.strokeBorder(selected ? Color.accentColor : AppPalette.border, lineWidth: selected ? 1.5 : 1) }
    }
}

struct TransparencyCheckerboard: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 8
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.95)))
            let rows = Int(ceil(size.height / side))
            let columns = Int(ceil(size.width / side))
            for row in 0..<rows {
                for column in 0..<columns where (row + column) % 2 == 0 {
                    context.fill(Path(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side,
                                             width: side, height: side)), with: .color(Color(white: 0.83)))
                }
            }
        }
    }
}

struct EditorToolbar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 12, content: content)
            .buttonStyle(.appToolbar)
            .frame(height: 42)
            .padding(.horizontal, EditorStyle.padding)
            .background(AppPalette.background)
    }
}

struct EditorExportButton: View {
    var isExporting: Bool
    var disabled: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isExporting { ProgressView().controlSize(.small) }
                Label(isExporting ? "正在导出…" : "导出图片", systemImage: "square.and.arrow.up")
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.appPrimary).controlSize(.large)
        .disabled(disabled || isExporting)
    }
}

private final class EditorSettingsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct EditorSettingsPanelButton<Content: View>: NSViewRepresentable {
    let isEnabled: Bool
    let contentRevision: String
    let panelSize: CGSize
    let content: (@escaping () -> Void) -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(contentRevision: contentRevision, panelSize: panelSize, content: content)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(frame: .zero)
        let symbol = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "导出设置")
        button.image = symbol?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.isBordered = false
        button.contentTintColor = AppPalette.nsText
        button.toolTip = "导出设置"
        button.setAccessibilityLabel("导出设置")
        button.target = context.coordinator
        button.action = #selector(Coordinator.togglePanel(_:))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.update(contentRevision: contentRevision, content: content)
        button.isEnabled = isEnabled
        if !isEnabled { context.coordinator.close() }
    }

    static func dismantleNSView(_ button: NSButton, coordinator: Coordinator) {
        coordinator.close()
    }

    @MainActor final class Coordinator: NSObject {
        private var contentRevision: String
        private let panelSize: CGSize
        private var content: (@escaping () -> Void) -> Content
        private var panel: EditorSettingsPanel?
        private var hostingView: NSHostingView<AnyView>?
        private var outsideClickMonitor: Any?
        private var resignObserver: NSObjectProtocol?

        init(contentRevision: String, panelSize: CGSize,
             content: @escaping (@escaping () -> Void) -> Content) {
            self.contentRevision = contentRevision
            self.panelSize = panelSize
            self.content = content
        }

        func prepare() {
            guard panel == nil else { return }
            let hostingView = NSHostingView(rootView: settingsView())
            hostingView.sizingOptions = []
            hostingView.frame = CGRect(origin: .zero, size: panelSize)
            let panel = EditorSettingsPanel(contentRect: CGRect(origin: .zero, size: panelSize),
                                            styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = true
            panel.hasShadow = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.contentView = hostingView
            panel.setContentSize(panelSize)
            hostingView.wantsLayer = true
            hostingView.layer?.cornerRadius = 10
            hostingView.layer?.masksToBounds = true
            self.hostingView = hostingView
            self.panel = panel
        }

        func update(contentRevision: String, content: @escaping (@escaping () -> Void) -> Content) {
            self.content = content
            guard self.contentRevision != contentRevision else { return }
            self.contentRevision = contentRevision
            hostingView?.rootView = settingsView()
        }

        @objc func togglePanel(_ sender: NSButton) {
            prepare()
            guard let panel, let parentWindow = sender.window else { return }
            if panel.isVisible {
                close()
            } else {
                panel.appearance = sender.effectiveAppearance
                let anchor = parentWindow.convertToScreen(sender.convert(sender.bounds, to: nil))
                let visible = parentWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
                let size = panel.frame.size
                let x = min(max(visible.minX + 8, anchor.maxX - size.width), visible.maxX - size.width - 8)
                let preferredY = anchor.maxY + 8
                let y = preferredY + size.height <= visible.maxY - 8
                    ? preferredY : max(visible.minY + 8, anchor.minY - size.height - 8)
                panel.setFrameOrigin(CGPoint(x: x, y: y))
                panel.makeKeyAndOrderFront(nil)
                outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                    [weak self, weak panel] event in
                    if event.window !== panel, panel?.attachedSheet == nil { self?.close() }
                    return event
                }
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
                ) { [weak self, weak panel] _ in
                    Task { @MainActor [weak self, weak panel] in
                        guard self?.panel === panel, panel?.attachedSheet == nil else { return }
                        self?.close()
                    }
                }
            }
        }

        func close() {
            if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor); self.outsideClickMonitor = nil }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
            panel?.makeFirstResponder(nil)
            panel?.orderOut(nil)
            // Reopening must start from the last saved values, even after Escape or a click outside.
            panel?.contentView = nil
            hostingView = nil
            panel = nil
        }

        private func settingsView() -> AnyView {
            AnyView(content { [weak self] in self?.close() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppPalette.background)
                .foregroundStyle(AppPalette.text)
                .buttonStyle(.appSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 10)))
        }
    }
}

struct EditorActionBar<SettingsControl: View>: View {
    var isExporting: Bool
    var disabled: Bool
    var exportDisabled = false
    var clearTitle = "清空画布"
    var requiresClearConfirmation = false
    @State private var confirmingClear = false
    var clear: () -> Void
    var export: () -> Void
    var settingsControl: SettingsControl

    var body: some View {
        HStack(spacing: 8) {
            Button(role: .destructive) {
                if requiresClearConfirmation { confirmingClear = true } else { clear() }
            } label: {
                Label(clearTitle, systemImage: "trash").fixedSize()
            }.buttonStyle(.appDestructive).frame(maxWidth: .infinity).disabled(disabled || isExporting)
            EditorExportButton(isExporting: isExporting, disabled: disabled || exportDisabled, action: export)
                .frame(maxWidth: .infinity)
            settingsControl.frame(width: 26, height: 26)
        }.controlSize(.large).frame(height: 44).padding(12)
        .alert("确定要\(clearTitle)吗？", isPresented: $confirmingClear) {
            Button("继续编辑", role: .cancel) {}
            Button(clearTitle, role: .destructive) {
                guard !disabled, !isExporting else { return }
                clear()
            }
        } message: {
            Text("当前排版尚未导出，清空后无法撤销。原始照片和项目素材会保留。")
        }
    }
}

struct EditorEmptyState: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36)).foregroundStyle(AppPalette.secondaryText)
            VStack(spacing: 8) {
                Text("添加照片，开始拼图")
                    .font(.title3.weight(.semibold))
                Text("从左侧素材栏拖入照片或整组照片，\n也可以从访达拖入或点击「添加照片」。")
                    .font(.callout).foregroundStyle(AppPalette.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}
