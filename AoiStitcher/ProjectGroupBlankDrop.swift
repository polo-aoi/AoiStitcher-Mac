import AppKit
import Combine
import QuartzCore
import SwiftUI

extension View {
    /// Hit-test the list in viewport coordinates, including gaps and unused space.
    func projectGroupBlankDrop(isActive: Bool, validAssetIDs: Set<UUID>,
                              layout: ProjectGroupListLayout? = nil,
                              onInsertGroup: ((Set<UUID>, Int) -> Bool)? = nil,
                              onCreateGroup: @escaping (Set<UUID>) -> Bool,
                              onTargetChange: @escaping (Bool) -> Void = { _ in }) -> some View {
        background(ProjectGroupBlankDropReader(isActive: isActive, validAssetIDs: validAssetIDs,
                                               layout: layout, onInsertGroup: onInsertGroup,
                                               onCreateGroup: onCreateGroup,
                                               onTargetChange: onTargetChange)
            .allowsHitTesting(false))
    }
}

private struct ProjectGroupBlankDropReader: NSViewRepresentable {
    let isActive: Bool
    let validAssetIDs: Set<UUID>
    let layout: ProjectGroupListLayout?
    let onInsertGroup: ((Set<UUID>, Int) -> Bool)?
    let onCreateGroup: (Set<UUID>) -> Bool
    let onTargetChange: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> ProjectGroupBlankDropReaderView {
        ProjectGroupBlankDropReaderView()
    }

    func updateNSView(_ view: ProjectGroupBlankDropReaderView, context: Context) {
        view.destination.reduceMotion = reduceMotion
        view.destination.listLayout = layout
        view.destination.onInsertGroup = onInsertGroup
        view.update(isActive: isActive, validAssetIDs: validAssetIDs,
                    onCreateGroup: onCreateGroup, onTargetChange: onTargetChange)
    }

    static func dismantleNSView(_ view: ProjectGroupBlankDropReaderView, coordinator: ()) {
        view.disconnect()
    }
}

@MainActor final class ProjectGroupBlankDropReaderView: NSView {
    let destination = ProjectGroupBlankDropView()
    private var attachmentScheduled = false
    private var disconnected = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(isActive: Bool, validAssetIDs: Set<UUID>,
                onCreateGroup: @escaping (Set<UUID>) -> Bool,
                onTargetChange: @escaping (Bool) -> Void) {
        disconnected = false
        destination.isActive = isActive
        destination.validAssetIDs = validAssetIDs
        destination.onCreateGroup = onCreateGroup
        destination.onTargetChange = onTargetChange
        scheduleAttach()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { destination.detach() } else { scheduleAttach() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { destination.detach() } else { scheduleAttach() }
    }

    private func scheduleAttach() {
        guard !disconnected, !attachmentScheduled else { return }
        attachmentScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.attachmentScheduled = false
            guard !self.disconnected, self.window != nil,
                  let scroll = self.enclosingScrollView else { return }
            self.destination.attach(to: scroll)
        }
    }

    func disconnect() {
        disconnected = true
        destination.isActive = false
        destination.detach()
        destination.onInsertGroup = nil
        destination.onCreateGroup = nil
        destination.onTargetChange = nil
    }
}

enum ProjectQuickGroupDropLayout {
    static let seamWidth: CGFloat = 64
    static let markerHeight: CGFloat = 30

    static func dropFrame(in list: CGRect) -> CGRect {
        // Keep the whole destination on the separator and material side.
        CGRect(x: list.minX - seamWidth, y: list.minY, width: seamWidth, height: list.height)
    }

    static func markerCenter(at y: CGFloat, height: CGFloat) -> CGFloat {
        let inset = min(markerHeight, height) / 2
        return min(height - inset, max(inset, y))
    }
}

private enum ProjectGroupDropMotion {
    static let appear: TimeInterval = 0.14
    static let disappear: TimeInterval = 0.09

    static func quickGroupAnimation(from oldY: CGFloat?, to newY: CGFloat?) -> Animation? {
        if let oldY, let newY {
            // Keep larger pointer jumps local to the current drop position.
            return abs(newY - oldY) <= 32 ? .easeOut(duration: 0.07) : nil
        }
        return .easeOut(duration: newY == nil ? disappear : appear)
    }
}

private struct ProjectQuickGroupDrop: NSViewRepresentable {
    let isActive: Bool
    let validAssetIDs: Set<UUID>
    let onCreateGroup: (Set<UUID>) -> Bool
    let onTargetChange: (Bool) -> Void
    @Binding var targetY: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> ProjectGroupBlankDropView {
        ProjectGroupBlankDropView(quickGroupTarget: true)
    }

    func updateNSView(_ view: ProjectGroupBlankDropView, context: Context) {
        view.onCreateGroup = onCreateGroup
        view.onTargetChange = onTargetChange
        let feedback = $targetY
        let reduceMotion = self.reduceMotion
        view.onQuickGroupTargetChange = { [weak view] in
            // The destination can clear its target during a SwiftUI update.
            DispatchQueue.main.async {
                guard let view, view.onQuickGroupTargetChange != nil else { return }
                let y = view.quickGroupTargetY
                let previous = feedback.wrappedValue
                guard previous != y else { return }
                let animation = reduceMotion ? nil : ProjectGroupDropMotion.quickGroupAnimation(from: previous, to: y)
                withAnimation(animation) { feedback.wrappedValue = y }
            }
        }
        view.validAssetIDs = validAssetIDs
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: ProjectGroupBlankDropView, coordinator: ()) {
        view.onQuickGroupTargetChange = nil
        view.onCreateGroup = nil
        view.isActive = false
        view.onTargetChange = nil
    }
}

extension EnvironmentValues {
    @Entry var isDraggingProjectPhotos = false
}

/// Keep the original layout while the drag affordances replace these controls.
struct HideDuringProjectPhotoDrag: ViewModifier {
    @Environment(\.isDraggingProjectPhotos) private var draggingPhotos

    func body(content: Content) -> some View {
        content
            .opacity(draggingPhotos ? 0 : 1)
            .allowsHitTesting(!draggingPhotos)
            .accessibilityHidden(draggingPhotos)
    }
}

struct ProjectGroupListBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ProjectGroupHeader: View {
    let groupCount: Int
    let placement: QuickGroupPlacement
    let selectedIDs: Set<UUID>
    let validAssetIDs: Set<UUID>
    let isActive: Bool
    let onCreateGroup: (Set<UUID>) -> Bool
    let onClearSelection: () -> Void

    private var canCreate: Bool {
        isActive && !selectedIDs.isEmpty && selectedIDs.isSubset(of: validAssetIDs)
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Text("照片组").font(.headline)
                Text("\(groupCount)").foregroundStyle(AppPalette.secondaryText).monospacedDigit()
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { if isActive { onClearSelection() } }
            Button {
                if canCreate { _ = onCreateGroup(selectedIDs) }
            } label: {
                HStack(spacing: 5) {
                    Label("拼一组", systemImage: "plus")
                    if canCreate {
                        Image(systemName: "return")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(canCreate ? .appPrimary : .appSecondary)
            .controlSize(.small)
            .fixedSize()
            .disabled(!canCreate)
            .accessibilityLabel("拼一组，创建照片组")
            .help(canCreate
                  ? "点击或按回车，将选中的 \(selectedIDs.count) 张照片拼成一组，放在列表\(placement.title)"
                  : "请选择未分组照片或组内的部分照片")
        }
        .padding(.horizontal, 8)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(AppPalette.background)
    }
}

/// Keep the destination attached to the visible list as it scrolls or resizes.
struct ProjectGroupDropArea: ViewModifier {
    let isActive: Bool
    let validAssetIDs: Set<UUID>
    let placement: QuickGroupPlacement
    let onCreateGroup: (Set<UUID>) -> Bool
    let onQuickTargetChange: (Bool) -> Void
    @ObservedObject private var drag = ProjectMaterialDragState.shared

    func body(content: Content) -> some View {
        let visible = isActive && !drag.assetIDs.isEmpty && drag.assetIDs.allSatisfy(validAssetIDs.contains)
        content
            .environment(\.isDraggingProjectPhotos, visible)
            .overlayPreferenceValue(ProjectGroupListBounds.self) { anchor in
                if let anchor {
                    GeometryReader { proxy in
                        ProjectQuickGroupDropOverlay(list: proxy[anchor], visible: visible,
                                                     isActive: isActive, validAssetIDs: validAssetIDs,
                                                     placement: placement, onCreateGroup: onCreateGroup,
                                                     onQuickTargetChange: onQuickTargetChange)
                    }
                    .allowsHitTesting(visible)
                }
            }
    }
}

private struct ProjectQuickGroupDropOverlay: View {
    let list: CGRect
    let visible: Bool
    let isActive: Bool
    let validAssetIDs: Set<UUID>
    let placement: QuickGroupPlacement
    let onCreateGroup: (Set<UUID>) -> Bool
    let onQuickTargetChange: (Bool) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var targetY: CGFloat?

    var body: some View {
        let drop = ProjectQuickGroupDropLayout.dropFrame(in: list)
        let dividerX = list.minX - ProjectSidebarMetrics.dividerWidth / 2
        let labelEdge = list.minX - ProjectSidebarMetrics.dividerWidth
        // Keep the hint on the material side at every sidebar width.
        let labelWidth = min(160, max(0, labelEdge))
        let markerY = targetY.map {
            list.minY + ProjectQuickGroupDropLayout.markerCenter(at: $0, height: list.height)
        }
        ZStack(alignment: .topLeading) {
            ProjectQuickGroupDrop(isActive: isActive, validAssetIDs: validAssetIDs,
                                  onCreateGroup: onCreateGroup, onTargetChange: onQuickTargetChange,
                                  targetY: $targetY)
                .frame(width: drop.width, height: drop.height)
                .position(x: drop.midX, y: drop.midY)
            if visible {
                if let markerY {
                    Capsule()
                        .fill(AppPalette.accent)
                        .frame(width: contrast == .increased ? 3 : 2.5,
                               height: min(ProjectQuickGroupDropLayout.markerHeight, drop.height))
                        .position(x: dividerX, y: markerY)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if labelWidth > 0, drop.height >= 16 {
                    if let markerY {
                        hint(isTargeted: true)
                            .frame(width: labelWidth, alignment: .trailing)
                            .position(x: labelEdge - labelWidth / 2, y: markerY)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    } else {
                        hint(isTargeted: false)
                            .frame(width: labelWidth, alignment: .trailing)
                            .position(x: labelEdge - labelWidth / 2, y: drop.midY)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .onChange(of: visible) { _, visible in
            if !visible { targetY = nil }
        }
    }

    private func hint(isTargeted: Bool) -> some View {
        HStack(spacing: 4) {
            if isTargeted {
                Text("松手建组").fontWeight(.semibold)
                Text("·").foregroundStyle(AppPalette.secondaryText)
                Text(placement.shortTitle).foregroundStyle(AppPalette.secondaryText)
            } else {
                Image(systemName: "plus").font(.system(size: 9, weight: .semibold))
                Text("快速拼组")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(isTargeted ? AppPalette.text : AppPalette.secondaryText)
        .lineLimit(1)
        .shadow(color: AppPalette.surface.opacity(0.95), radius: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("快速拼组")
        .accessibilityValue(Text(placement.shortTitle))
        .accessibilityHint(isTargeted ? Text("松手建组") : Text("拖到两栏分隔线"))
    }
}

@MainActor final class ProjectGroupBlankDropView: NSView {
    private(set) weak var scrollView: NSScrollView?
    let isQuickGroupTarget: Bool
    var listLayout: ProjectGroupListLayout? {
        didSet {
            if (oldValue == nil) != (listLayout == nil) { updateInsertionMarker(animated: false) }
        }
    }
    var reduceMotion = false {
        didSet {
            if reduceMotion, !oldValue { insertionMarker.removeAllAnimations() }
        }
    }
    var onInsertGroup: ((Set<UUID>, Int) -> Bool)?
    override var isFlipped: Bool { true }

    private enum Target: Equatable {
        case quick(y: CGFloat)
        case gap(index: Int, y: CGFloat)
        case blank(y: CGFloat)
    }

    private var target: Target? {
        didSet {
            guard oldValue != target else { return }
            if isQuickGroupTarget {
                onQuickGroupTargetChange?()
            } else {
                updateInsertionMarker()
            }
            if (oldValue == nil) != (target == nil) { onTargetChange?(target != nil) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isQuickGroupTarget { updateRegistration(for: ProjectMaterialDragState.shared.assetIDs) }
    }

    var validAssetIDs: Set<UUID> = [] { didSet { updateRegistration(for: ProjectMaterialDragState.shared.assetIDs) } }
    var isActive = true { didSet { updateRegistration(for: ProjectMaterialDragState.shared.assetIDs) } }
    var onCreateGroup: ((Set<UUID>) -> Bool)?
    var onTargetChange: ((Bool) -> Void)?
    var onQuickGroupTargetChange: (() -> Void)?
    var isDropTarget: Bool { target != nil }
    var quickGroupTargetY: CGFloat? {
        if case .quick(let y) = target { return y }
        return nil
    }
    private var observations: [NSObjectProtocol] = []
    private var dragObservation: AnyCancellable?
    private weak var forwardedDestination: NSView?
    private let insertionMarker = CALayer()

    override convenience init(frame: NSRect) {
        self.init(frame: frame, quickGroupTarget: false)
    }

    init(frame: NSRect = .zero, quickGroupTarget: Bool) {
        isQuickGroupTarget = quickGroupTarget
        super.init(frame: frame)
        if !isQuickGroupTarget {
            wantsLayer = true
            insertionMarker.cornerRadius = 0.75
            insertionMarker.opacity = 0
            layer?.addSublayer(insertionMarker)
            updateInsertionMarkerColor()
        }
        dragObservation = ProjectMaterialDragState.shared.$assetIDs.sink { [weak self] ids in
            // Published sends before its stored property changes. Use the
            // incoming selection, including cancellation, to register now.
            self?.updateRegistration(for: ids)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(to scroll: NSScrollView) {
        guard scrollView !== scroll else { updateFrame(); return }
        detach()
        scrollView = scroll
        let clip = scroll.contentView
        clip.addSubview(self, positioned: .above, relativeTo: nil)
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: clip,
                                                                       queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFrame() }
            })
        }
        updateFrame()
        updateRegistration(for: ProjectMaterialDragState.shared.assetIDs)
    }

    func detach() {
        clearTarget()
        forwardedDestination?.draggingExited(nil)
        forwardedDestination = nil
        unregisterDraggedTypes()
        observations.forEach(NotificationCenter.default.removeObserver)
        observations.removeAll()
        removeFromSuperview()
        scrollView = nil
    }

    private func updateFrame() {
        guard let clip = scrollView?.contentView else { return }
        frame = clip.bounds
    }

    override func layout() {
        super.layout()
        if !isQuickGroupTarget { updateInsertionMarker() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !isQuickGroupTarget { updateInsertionMarkerColor() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActive, onCreateGroup != nil, !currentDragIDs.isEmpty, let superview,
              frame.contains(point), acceptsPoint(superview.convert(point, to: nil)) else { return nil }
        return self
    }

    private var currentDragIDs: Set<UUID> {
        let ids = Set(ProjectMaterialDragState.shared.assetIDs)
        return ids.isSubset(of: validAssetIDs) ? ids : []
    }

    private func acceptsPoint(_ windowPoint: NSPoint) -> Bool {
        if isQuickGroupTarget {
            let localPoint = convert(windowPoint, from: nil)
            return window != nil && !isHiddenOrHasHiddenAncestor
                && bounds.contains(localPoint) && visibleRect.contains(localPoint)
        }
        guard let scrollView, scrollView.window != nil, let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        guard clip.bounds.contains(clip.convert(windowPoint, from: nil)) else { return false }
        if listLayout != nil { return true }
        // The overlay is a sibling of the document. Hit-test only the document
        // to avoid recursively hitting this overlay again.
        let point = document.superview?.convert(windowPoint, from: nil) ?? windowPoint
        var hit = document.hitTest(point)
        while let view = hit, view !== document {
            if view is ProjectPhotoGroupContainerView || view is ProjectMaterialDocumentView
                || view is ProjectPhotoGroupHandleView || view is NSScrollView
                || view is NSControl || view is NSText { return false }
            hit = view.superview
        }
        return true
    }

    /// A gap is easy to aim at without enlarging it in the resting layout.
    /// Resolve in document coordinates again after each scroll and at mouse-up.
    private func creationTarget(at windowPoint: CGPoint, autoscroll: Bool) -> Target? {
        if isQuickGroupTarget {
            guard acceptsPoint(windowPoint) else { return nil }
            return .quick(y: convert(windowPoint, from: nil).y - bounds.minY)
        }
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        let point = clip.convert(windowPoint, from: nil)
        guard clip.bounds.contains(point) else { return nil }
        guard let listLayout else { return acceptsPoint(windowPoint) ? .blank(y: 2) : nil }
        if listLayout.count == 0 { return .blank(y: listLayout.line(at: 0)) }
        if autoscroll { ProjectGroupListLayout.autoscroll(scrollView, at: point) }
        let y = document.convert(windowPoint, from: nil).y
        let slot = listLayout.nearestSlot(to: y)
        let line = listLayout.line(at: slot)
        let localY = convert(CGPoint(x: 0, y: line), from: document).y
        if abs(y - line) <= 12, localY >= 0, localY <= bounds.height {
            return .gap(index: slot, y: localY)
        }
        if slot == listLayout.count, y > line { return .blank(y: localY) }
        return nil
    }

    private func rowDestination(for sender: NSDraggingInfo) -> NSView? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let point = scrollView.contentView.convert(sender.draggingLocation, from: nil)
        guard scrollView.contentView.bounds.contains(point) else { return nil }
        var hit = document.hitTest(point)
        while let view = hit, view !== document {
            // In-row sorting needs the original photo board. Other photos go
            // to the whole row so that its entire rounded outline lights up.
            if let board = view as? ProjectMaterialDocumentView,
               listLayout == nil || board === (sender.draggingSource as? ProjectMaterialDocumentView) {
                return board
            }
            if let row = view as? ProjectPhotoGroupContainerView { return row }
            hit = view.superview
        }
        return nil
    }

    private func forward(to next: NSView?, sender: NSDraggingInfo) {
        guard next !== forwardedDestination else { return }
        forwardedDestination?.draggingExited(sender)
        forwardedDestination = next
        if let next { _ = next.draggingEntered(sender) }
    }

    private func assetIDs(from sender: NSDraggingInfo) -> Set<UUID> {
        guard isActive, window != nil, !isHiddenOrHasHiddenAncestor, onCreateGroup != nil,
              sender.draggingSource is ProjectMaterialDocumentView,
              sender.draggingPasteboard.availableType(from: [ProjectPhotoGroupDragPayload.type]) == nil,
              let data = sender.draggingPasteboard.data(forType: ProjectMaterialBoard.assetPasteboardType),
              let values = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        let decoded = values.compactMap(UUID.init(uuidString:))
        let ids = Set(decoded)
        guard decoded.count == values.count, !ids.isEmpty, ids == currentDragIDs else { return [] }
        return ids
    }

    private enum Drop {
        case create(Set<UUID>, Target)
        case existing(NSView)
    }

    private func resolve(_ sender: NSDraggingInfo, autoscroll: Bool = false) -> Drop? {
        let ids = assetIDs(from: sender)
        guard !ids.isEmpty else {
            forward(to: nil, sender: sender)
            target = nil
            return nil
        }
        if let next = creationTarget(at: sender.draggingLocation, autoscroll: autoscroll) {
            forward(to: nil, sender: sender)
            target = next
            return .create(ids, next)
        }
        target = nil
        let row = rowDestination(for: sender)
        forward(to: row, sender: sender)
        return row.map(Drop.existing)
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        switch resolve(sender, autoscroll: true) {
        case .create: return .move
        case .existing(let row): return row.draggingUpdated(sender)
        case nil: return []
        }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        switch resolve(sender) {
        case .create: return true
        case .existing(let row): return row.prepareForDragOperation(sender)
        case nil: return false
        }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            clearTarget()
            forwardedDestination = nil
        }
        switch resolve(sender) {
        case .create(let ids, .gap(let index, _)): return onInsertGroup?(ids, index) ?? false
        case .create(let ids, .blank): return onCreateGroup?(ids) ?? false
        case .create(let ids, .quick): return onCreateGroup?(ids) ?? false
        case .existing(let row): return row.performDragOperation(sender)
        case nil: return false
        }
    }

    private var insertionMarkerFrame: CGRect? {
        guard let target, listLayout != nil else { return nil }
        let y: CGFloat
        switch target {
        case .quick: return nil
        case .gap(_, let lineY), .blank(let lineY): y = lineY
        }
        let inset = ProjectGroupListLayout.spacing + 5
        let thickness = 2 * insertionMarker.cornerRadius
        guard bounds.width > 2 * inset, bounds.height >= 4 else { return nil }
        let lineY = min(bounds.maxY - 2, max(bounds.minY + 2, y))
        return CGRect(x: bounds.minX + inset, y: lineY - thickness / 2,
                      width: bounds.width - 2 * inset, height: thickness)
    }

    private func updateInsertionMarkerColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            insertionMarker.backgroundColor = AppPalette.nsAccent.cgColor
        }
        CATransaction.commit()
    }

    private func updateInsertionMarker(animated: Bool = true) {
        let rect = insertionMarkerFrame
        let showing = rect != nil
        let previousOpacity = insertionMarker.opacity
        let previousPresentation = insertionMarker.presentation()
        let visibilityChanged = showing != (previousOpacity > 0)
        guard rect != nil || visibilityChanged else {
            if !animated { insertionMarker.removeAllAnimations() }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let rect {
            let markerFrame = convertToLayer(rect)
            insertionMarker.bounds.size = markerFrame.size
            insertionMarker.position = CGPoint(x: markerFrame.midX, y: markerFrame.midY)
        }
        insertionMarker.opacity = showing ? 1 : 0
        CATransaction.commit()

        guard animated, !reduceMotion else {
            insertionMarker.removeAllAnimations()
            return
        }
        guard visibilityChanged else { return }

        let duration = showing ? ProjectGroupDropMotion.appear : ProjectGroupDropMotion.disappear
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = previousPresentation?.opacity ?? previousOpacity
        fade.toValue = insertionMarker.opacity
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        insertionMarker.add(fade, forKey: "dropOpacity")

        if showing {
            // Change length in place. The marker's position always stays on the current slot.
            let expand = CABasicAnimation(keyPath: "transform.scale.x")
            expand.fromValue = previousOpacity > 0 || (previousPresentation?.opacity ?? 0) > 0 ? 1 : 0.88
            expand.toValue = 1
            expand.duration = duration
            expand.timingFunction = fade.timingFunction
            insertionMarker.add(expand, forKey: "dropLength")
        }
    }

    private func clearTarget() {
        target = nil
        if !isQuickGroupTarget { insertionMarker.removeAllAnimations() }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        forwardedDestination?.draggingExited(sender)
        forwardedDestination = nil
        target = nil
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        forwardedDestination?.draggingEnded(sender)
        forwardedDestination = nil
        clearTarget()
    }

    private func updateRegistration(for ids: [UUID]) {
        let selected = Set(ids)
        let installed = isQuickGroupTarget ? window != nil : scrollView != nil
        if isActive, installed, !selected.isEmpty, selected.isSubset(of: validAssetIDs) {
            if registeredDraggedTypes.isEmpty {
                registerForDraggedTypes([ProjectMaterialBoard.assetPasteboardType])
            }
        } else {
            if !registeredDraggedTypes.isEmpty { unregisterDraggedTypes() }
            forwardedDestination?.draggingExited(nil)
            forwardedDestination = nil
            clearTarget()
        }
    }
}
