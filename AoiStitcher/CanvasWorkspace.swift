import SwiftUI
import AppKit

struct CanvasWorkspace: NSViewRepresentable {
    @ObservedObject var store: CanvasStore
    var isActive: Bool
    var settings: CanvasInteractionSettings
    var materialLibrary: ProjectLibraryStore?
    var defaultPaperPlacement: CanvasPaperPlacement = .contain
    var onCrop: (CanvasLayer) -> Void
    var onReplace: (CanvasLayer) -> Void
    var onPaperDrop: (PaperLibraryDragPayload) -> Bool = { _ in false }

    func makeNSView(context: Context) -> CanvasWorkspaceView {
        let view = CanvasWorkspaceView()
        view.store = store; view.onCrop = onCrop; view.onReplace = onReplace
        view.materialLibrary = materialLibrary
        view.onPaperDrop = onPaperDrop
        view.isActive = isActive; view.settings = settings
        view.defaultPaperPlacement = defaultPaperPlacement
        return view
    }

    func updateNSView(_ view: CanvasWorkspaceView, context: Context) {
        view.isActive = isActive
        view.settings = settings
        view.defaultPaperPlacement = defaultPaperPlacement
        view.onCrop = onCrop
        view.onReplace = onReplace
        view.materialLibrary = materialLibrary
        view.onPaperDrop = onPaperDrop
        view.synchronizeDocument()
        view.refreshSelectionToolbar()
        if view.lastFitRequest != store.fitRequest {
            view.lastFitRequest = store.fitRequest
            view.resetViewport()
        }
    }

    static func dismantleNSView(_ view: CanvasWorkspaceView, coordinator: ()) {
        view.disconnect()
    }
}

final class CanvasWorkspaceView: NSView {
    var store: CanvasStore!
    weak var materialLibrary: ProjectLibraryStore?
    var snapshot: CanvasRenderSnapshot?
    private var detailTasks: [UUID: Task<Void, Never>] = [:]
    private var demands: [UUID: DetailRequest] = [:]
    private var tiles: [UUID: DetailTile] = [:]

    private func dropDetails() {
        detailTasks.values.forEach { $0.cancel() }
        detailTasks.removeAll()
        demands.removeAll()
        tiles.removeAll()
    }

    private func resolveDetails(_ display: inout CanvasRenderSnapshot) {
        guard isActive, let window, scale > 0 else { dropDetails(); return }
        let clip = CGRect(origin: canvasPoint(bounds.origin),
                          size: CGSize(width: bounds.width / scale, height: bounds.height / scale))
            .intersection(CGRect(origin: .zero, size: display.size))
        var next: [UUID: DetailRequest] = [:]
        // Bound the aggregate cost of overlapping photo layers. Favor the top
        // layers and always allow one large visible region on a high-DPI screen.
        var remainingPixels: CGFloat = 48_000_000
        for i in display.layers.indices.reversed() {
            let layer = display.layers[i]
            guard layer.bounds.intersects(clip), let base = layer.image else { continue }
            let frame = CGRect(x: -layer.size.width / 2, y: -layer.size.height / 2,
                               width: layer.size.width, height: layer.size.height)
            if let source = layer.source {
                let visible = clip.offsetBy(dx: -layer.center.x, dy: -layer.center.y)
                    .applying(.init(rotationAngle: -layer.rotation * .pi / 180))
                guard let request = DetailRequest(url: source.url, revision: source.revision, token: layer.id,
                                                  base: base, frame: frame, visible: visible,
                                                  scale: scale * window.backingScaleFactor) else { continue }
                let ratio = min(1, CGFloat(request.limit) / max(source.size.width, source.size.height))
                let fraction = request.region.width * request.region.height
                let cost = source.size.width * source.size.height * ratio * ratio * (fraction >= 0.8 ? 1 : fraction)
                guard next.isEmpty || cost <= remainingPixels else { continue }
                remainingPixels -= cost
                next[layer.id] = request
                if let tile = tiles[layer.id], tile.covers(request) { display.layers[i].detail = tile }
            } else if max(frame.width, frame.height) * scale * window.backingScaleFactor > CGFloat(max(base.width, base.height)),
                      let full = store.document.layers.first(where: { $0.id == layer.id })?.image {
                display.layers[i].image = full
            }
        }
        guard demands != next else { return }
        for id in demands.keys where demands[id] != next[id] {
            detailTasks.removeValue(forKey: id)?.cancel()
            if next[id] == nil { tiles[id] = nil }
        }
        for layer in display.layers.reversed() {
            let id = layer.id
            guard let request = next[id], demands[id] != request else { continue }
            detailTasks[id] = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let result = await DetailDecoder.shared.tile(request)
                guard !Task.isCancelled, let self, self.demands[id] == request else { return }
                self.detailTasks[id] = nil
                self.tiles[id] = result
                self.needsDisplay = true
            }
        }
        demands = next
    }

    var onCrop: ((CanvasLayer) -> Void)?
    var onReplace: ((CanvasLayer) -> Void)?
    var onPaperDrop: ((PaperLibraryDragPayload) -> Bool)?
    var isActive = true {
        didSet {
            guard oldValue != isActive else { return }
            if isActive {
                registerForDraggedTypes([EditorMaterialDragSource.type, .fileURL, NSPasteboard.PasteboardType("com.aoipic.paper-url"),
                                         PaperLibraryDragPayload.type])
            } else {
                dropDetails()
                unregisterDraggedTypes()
                finishInteraction(clearKeyboard: true)
            }
            needsDisplay = true
            updateSelectionToolbar()
        }
    }
    var settings = CanvasInteractionSettings() {
        didSet { if settings != oldValue { finishInteraction(clearKeyboard: true) } }
    }
    var defaultPaperPlacement: CanvasPaperPlacement = .contain
    var lastFitRequest = -1
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    private var spacePressed = false
    private var dragStart = CGPoint.zero
    private var initialLayer: CanvasLayer?
    private var previewLayer: CanvasLayer?
    private var previewLayerIndex: Int?
    private var interactionRevision: UInt64?
    private var snapshotRevision: UInt64?
    private var lastSelectionID: UUID?
    private var zoomPublication: DispatchWorkItem?
    private var panStart = CGPoint.zero
    private var guideX = false
    private var guideY = false
    private var rightClickStart: CGPoint?
    private var rightClickLayerID: UUID?
    private var rightClickDidDrag = false
    private var keyboardMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private enum Interaction { case move, resize(Int), rotate, pan }
    private var interaction: Interaction?
    private var selectionToolbar: NSHostingView<CanvasSelectionToolbar>?
    private var selectionToolbarSize = CGSize.zero
    private var selectionToolbarKind: CanvasLayerKind?
    private var selectionToolbarHasImage = false
    private var selectionToolbarPlacement: CanvasPaperPlacement?
    private let cornerSigns = [CGPoint(x: -1, y: -1), CGPoint(x: 1, y: -1),
                               CGPoint(x: 1, y: 1), CGPoint(x: -1, y: 1)]
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([EditorMaterialDragSource.type, .fileURL, NSPasteboard.PasteboardType("com.aoipic.paper-url"),
                                 PaperLibraryDragPayload.type])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("拼图画布。使用素材列表选择图片，方向键移动，Shift 加方向键移动十个像素。")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disconnect()
        guard let window else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown
        ]) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyboardEvent(event)
        }
        for (name, object) in [(NSWindow.didResignKeyNotification, window as AnyObject),
                               (NSWindow.didBecomeKeyNotification, window as AnyObject),
                               (NSApplication.didResignActiveNotification, NSApp as AnyObject),
                               (NSApplication.didBecomeActiveNotification, NSApp as AnyObject),
                               (NSWindow.willBeginSheetNotification, window as AnyObject),
                               (NSWindow.didEndSheetNotification, window as AnyObject)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                self?.finishInteraction(clearKeyboard: true)
                if name == NSWindow.willBeginSheetNotification {
                    self?.selectionToolbar?.isHidden = true
                } else {
                    self?.updateSelectionToolbar()
                }
            })
        }
        updateSelectionToolbar()
    }

    override func viewDidHide() {
        super.viewDidHide()
        dropDetails()
        finishInteraction(clearKeyboard: true)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        needsDisplay = true
        updateSelectionToolbar()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSelectionToolbar()
    }

    func disconnect() {
        dropDetails()
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor); self.keyboardMonitor = nil }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        zoomPublication?.cancel(); zoomPublication = nil
        finishInteraction(clearKeyboard: true)
        selectionToolbar?.removeFromSuperview()
        selectionToolbar = nil
        selectionToolbarSize = .zero
        selectionToolbarKind = nil
        selectionToolbarPlacement = nil
    }

    func synchronizeDocument() {
        guard let store else { return }
        if lastSelectionID != store.selectedID {
            lastSelectionID = store.selectedID
            needsDisplay = true
            updateSelectionToolbar()
        }
        guard snapshotRevision != store.documentRevision || snapshot == nil else { return }
        if let interactionRevision, interactionRevision != store.documentRevision {
            finishInteraction(clearKeyboard: true, commit: false)
            return
        }
        if !store.document.showsCanvas { dropDetails() }
        snapshot = CanvasRenderSnapshot(store.document, preview: true)
        snapshotRevision = store.documentRevision
        needsDisplay = true
        updateSelectionToolbar()
    }

    private var acceptsInteraction: Bool {
        isActive && !isHiddenOrHasHiddenAncestor && window?.isKeyWindow == true && window?.attachedSheet == nil
    }

    private func handleKeyboardEvent(_ event: NSEvent) -> NSEvent? {
        guard acceptsInteraction, let window, event.window === window || event.window == nil else { return event }
        // Menu shortcuts can bypass keyDown on the view. Finish the local
        // preview before export, undo or another command reads the document.
        if event.type == .keyDown, event.modifierFlags.contains(.command),
           interaction != nil || rightClickStart != nil {
            finishInteraction(clearKeyboard: true)
        }
        let textInput = window.firstResponder is NSTextView || window.firstResponder is NSTextField
        if textInput {
            spacePressed = false
            stopKeyboardPan()
            return event
        }
        if event.type == .keyUp, event.keyCode == 49, spacePressed {
            spacePressed = false
            stopKeyboardPan()
            NSCursor.arrow.set()
            return nil
        }
        if event.type == .flagsChanged, settings.panMode == .keyboard, settings.panKey != .space,
           !event.modifierFlags.contains(settings.panKey.modifierFlags) {
            stopKeyboardPan()
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if !bounds.contains(eventPoint(event)) {
                spacePressed = false
                stopKeyboardPan()
            }
            return event
        }
        // Keyboard events lack pointer coordinates. Observe only Space over
        // this active viewport, so panning also works before its first click.
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "q",
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           bounds.contains(pointer), interaction == nil, rightClickStart == nil {
            resetViewport()
            return nil
        }
        if event.type == .keyDown, event.keyCode == 49,
           settings.panMode == .keyboard, settings.panKey == .space,
           spacePressed || bounds.contains(pointer) {
            spacePressed = true
            NSCursor.openHand.set()
            return nil
        }
        return event
    }

    private func keyboardPanRequested(_ event: NSEvent) -> Bool {
        settings.panMode == .keyboard && (settings.panKey == .space
            ? spacePressed : event.modifierFlags.contains(settings.panKey.modifierFlags))
    }

    private func stopKeyboardPan() {
        if case .pan = interaction, rightClickStart == nil {
            finishInteraction(clearKeyboard: false)
        }
    }

    private var fitScale: CGFloat {
        guard let size = snapshot?.size else { return 1 }
        return max(0.01, min((bounds.width - 100) / size.width, (bounds.height - 100) / size.height))
    }
    private var scale: CGFloat { fitScale * zoom }
    private var origin: CGPoint {
        guard let size = snapshot?.size else { return .zero }
        return CGPoint(x: (bounds.width - size.width * scale) / 2 + pan.x,
                       y: (bounds.height - size.height * scale) / 2 + pan.y)
    }
    private func canvasPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }
    private func eventPoint(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    func resetViewport() {
        finishInteraction(clearKeyboard: true)
        zoomPublication?.cancel(); zoomPublication = nil
        zoom = 1; pan = .zero
        store?.displayedZoom = 1
        needsDisplay = true
        updateSelectionToolbar()
    }

    // Fixed-size preview tile, independent of document dimensions and zoom.
    private static let transparencyPattern = NSColor(patternImage: NSImage(
        size: CGSize(width: 16, height: 16), flipped: false
    ) { rect in
        NSColor(calibratedWhite: 0.95, alpha: 1).setFill()
        rect.fill()
        NSColor(calibratedWhite: 0.83, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: 8, height: 8).fill()
        CGRect(x: 8, y: 8, width: 8, height: 8).fill()
        return true
    })

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(calibratedWhite: 0.14, alpha: 1)
              : NSColor(calibratedWhite: 0.90, alpha: 1)).setFill()
        bounds.fill()
        guard let snapshot, store.document.showsCanvas,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let canvasRect = CGRect(origin: origin,
                                size: CGSize(width: snapshot.size.width * scale,
                                             height: snapshot.size.height * scale))
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 10,
                          color: NSColor.black.withAlphaComponent(dark ? 0.28 : 0.13).cgColor)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(canvasRect)
        context.restoreGState()
        if snapshot.background.alpha < 1 {
            context.saveGState()
            Self.transparencyPattern.setFill()
            canvasRect.fill()
            context.restoreGState()
        }
        context.saveGState()
        context.clip(to: bounds)
        context.translateBy(x: origin.x, y: origin.y); context.scaleBy(x: scale, y: scale)
        var display = snapshot
        resolveDetails(&display)
        CanvasRenderer.draw(display, in: context,
                            interpolationQuality: interaction != nil || rightClickDidDrag || zoomPublication != nil ? .medium : .high)
        if guideX || guideY {
            context.setStrokeColor(NSColor.systemTeal.cgColor); context.setLineWidth(1 / scale)
            if guideX { context.move(to: CGPoint(x: snapshot.size.width / 2, y: 0)); context.addLine(to: CGPoint(x: snapshot.size.width / 2, y: snapshot.size.height)) }
            if guideY { context.move(to: CGPoint(x: 0, y: snapshot.size.height / 2)); context.addLine(to: CGPoint(x: snapshot.size.width, y: snapshot.size.height / 2)) }
            context.strokePath()
        }
        if let layer = previewLayer ?? store.selectedLayer { drawSelection(layer, context: context) }
        context.restoreGState()
        context.setStrokeColor((dark ? NSColor.white.withAlphaComponent(0.22)
                                     : NSColor.black.withAlphaComponent(0.13)).cgColor)
        context.setLineWidth(1)
        context.stroke(canvasRect.insetBy(dx: 0.5, dy: 0.5))
    }

    private func drawSelection(_ layer: CanvasLayer, context: CGContext) {
        context.saveGState()
        context.translateBy(x: layer.center.x, y: layer.center.y); context.rotate(by: layer.rotation * .pi / 180)
        let rect = CGRect(x: -layer.size.width / 2, y: -layer.size.height / 2, width: layer.size.width, height: layer.size.height)
        let accent = layer.locked ? NSColor.secondaryLabelColor : AppPalette.nsAccent
        context.setStrokeColor(accent.cgColor); context.setLineWidth(1.5 / scale)
        context.stroke(rect)
        guard !layer.locked else { context.restoreGState(); return }
        let radius = 4.5 / scale
        for sign in cornerSigns {
            let point = CGPoint(x: sign.x * layer.size.width / 2, y: sign.y * layer.size.height / 2)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            context.strokeEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        }
        let rotationY = -layer.size.height / 2 - 26 / scale
        context.move(to: CGPoint(x: 0, y: rect.minY)); context.addLine(to: CGPoint(x: 0, y: rotationY)); context.strokePath()
        context.setFillColor(NSColor.white.cgColor)
        let rotationRect = CGRect(x: -radius, y: rotationY - radius, width: radius * 2, height: radius * 2)
        context.fillEllipse(in: rotationRect); context.strokeEllipse(in: rotationRect)
        context.restoreGState()
    }

    private func handle(at point: CGPoint, layer: CanvasLayer) -> Interaction? {
        guard !layer.locked else { return nil }
        let local = CanvasGeometry.localPoint(point, center: layer.center, rotation: layer.rotation)
        let tolerance = 10 / scale
        let rotatePoint = CGPoint(x: 0, y: -layer.size.height / 2 - 26 / scale)
        if hypot(local.x - rotatePoint.x, local.y - rotatePoint.y) < tolerance { return .rotate }
        for (index, sign) in cornerSigns.enumerated() {
            if hypot(local.x - sign.x * layer.size.width / 2, local.y - sign.y * layer.size.height / 2) < tolerance {
                return .resize(index)
            }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsInteraction, bounds.contains(eventPoint(event)) else { return }
        finishInteraction(clearKeyboard: false)
        synchronizeDocument()
        let keyboardPan = keyboardPanRequested(event)
        if event.modifierFlags.contains(.control), !keyboardPan { rightMouseDown(with: event); return }
        window?.makeFirstResponder(self)
        let point = eventPoint(event)
        dragStart = canvasPoint(point); panStart = pan
        if keyboardPan {
            dragStart = point; interaction = .pan; NSCursor.closedHand.set(); return
        }
        if let selected = store.selectedLayer, let selectedHandle = handle(at: dragStart, layer: selected) {
            beginLayerInteraction(selected, interaction: selectedHandle); return
        }
        let hit = layer(at: dragStart)
        store.selectedID = hit?.id
        updateSelectionToolbar()
        if event.clickCount == 2, let hit, hit.kind == .photo, !hit.locked {
            onCrop?(hit)
        } else if let hit, !hit.locked {
            beginLayerInteraction(hit, interaction: .move)
        }
        needsDisplay = true
    }

    private func beginLayerInteraction(_ layer: CanvasLayer, interaction: Interaction) {
        initialLayer = layer
        interactionRevision = store.documentRevision
        previewLayerIndex = snapshot?.layers.firstIndex { $0.id == layer.id }
        self.interaction = interaction
    }

    private func layer(at point: CGPoint) -> CanvasLayer? {
        guard CGRect(origin: .zero, size: store.document.size).contains(point) else { return nil }
        return store.document.layers.reversed().first { layer in
            let local = CanvasGeometry.localPoint(point, center: layer.center, rotation: layer.rotation)
            return abs(local.x) <= layer.size.width / 2 && abs(local.y) <= layer.size.height / 2
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard acceptsInteraction, bounds.contains(eventPoint(event)) else { return }
        window?.makeFirstResponder(self)
        finishInteraction(clearKeyboard: false)
        let point = eventPoint(event)
        rightClickStart = point
        rightClickLayerID = layer(at: canvasPoint(point))?.id
        panStart = pan
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard acceptsInteraction, let start = rightClickStart else { return }
        let point = eventPoint(event)
        if hypot(point.x - start.x, point.y - start.y) >= EditorScroll.rightDragThreshold { rightClickDidDrag = true }
        guard rightClickDidDrag, settings.panMode == .rightMouse else { return }
        pan = CGPoint(x: panStart.x + point.x - start.x, y: panStart.y + point.y - start.y)
        NSCursor.closedHand.set()
        needsDisplay = true
        updateSelectionToolbar()
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let start = rightClickStart else { return }
        let point = eventPoint(event)
        let isClick = !rightClickDidDrag && hypot(point.x - start.x, point.y - start.y) < EditorScroll.rightDragThreshold
        let clickedID = rightClickLayerID
        finishInteraction(clearKeyboard: false)
        if acceptsInteraction, isClick, bounds.contains(point),
           let hit = store.document.layers.first(where: { $0.id == clickedID }) {
            store.selectedID = hit.id
            updateSelectionToolbar()
            let menu = CanvasLayerMenu(layer: hit, store: store,
                                       onCrop: { [weak self] in self?.onCrop?($0) },
                                       onReplace: { [weak self] in self?.onReplace?($0) })
            selectionToolbar?.isHidden = true
            menu.popUp(positioning: nil, at: point, in: self)
            updateSelectionToolbar()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if rightClickStart != nil { rightMouseDragged(with: event); return }
        guard acceptsInteraction else { finishInteraction(clearKeyboard: true); return }
        guard let interaction else { return }
        if case .pan = interaction {
            let point = eventPoint(event)
            pan = CGPoint(x: panStart.x + point.x - dragStart.x, y: panStart.y + point.y - dragStart.y)
            needsDisplay = true; updateSelectionToolbar(); return
        }
        guard let layer = initialLayer, interactionRevision == store.documentRevision else {
            finishInteraction(clearKeyboard: true, commit: false)
            return
        }
        let point = canvasPoint(eventPoint(event))
        var updated = layer
        invalidatePreview(previewLayer ?? layer)
        invalidateGuides()
        guideX = false; guideY = false
        switch interaction {
        case .move:
            var center = CGPoint(x: layer.center.x + point.x - dragStart.x, y: layer.center.y + point.y - dragStart.y)
            if !event.modifierFlags.contains(.option) {
                let canvas = store.document.size
                if abs(center.x - canvas.width / 2) < 6 / scale { center.x = canvas.width / 2; guideX = true }
                if abs(center.y - canvas.height / 2) < 6 / scale { center.y = canvas.height / 2; guideY = true }
            }
            updated.center = center
        case .rotate:
            let initialAngle = atan2(dragStart.y - layer.center.y, dragStart.x - layer.center.x)
            let angle = atan2(point.y - layer.center.y, point.x - layer.center.x)
            var degrees = layer.rotation + (angle - initialAngle) * 180 / .pi
            if event.modifierFlags.contains(.shift) { degrees = (degrees / 15).rounded() * 15 }
            let normalized = ((degrees + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180
            updated.rotation = normalized
        case .resize(let index):
            updated = resized(layer, corner: index, to: point, keepAspect: layer.preservesAspect || event.modifierFlags.contains(.shift))
        case .pan: break
        }
        previewLayer = updated
        if let previewLayerIndex, snapshot?.layers.indices.contains(previewLayerIndex) == true {
            snapshot?.layers[previewLayerIndex] = CanvasRenderLayer(updated, preview: true)
        }
        invalidatePreview(updated)
        invalidateGuides()
        updateSelectionToolbar()
    }

    private func invalidatePreview(_ layer: CanvasLayer) {
        let rect = CanvasRenderLayer(layer, preview: true).bounds
        let viewRect = CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
                              width: rect.width * scale, height: rect.height * scale)
        // Include selection handles and the rotation handle outside the photo.
        setNeedsDisplay(viewRect.insetBy(dx: -40, dy: -40))
    }

    private func invalidateGuides() {
        guard let size = snapshot?.size else { return }
        if guideX {
            setNeedsDisplay(CGRect(x: origin.x + size.width * scale / 2 - 2, y: origin.y,
                                   width: 4, height: size.height * scale))
        }
        if guideY {
            setNeedsDisplay(CGRect(x: origin.x, y: origin.y + size.height * scale / 2 - 2,
                                   width: size.width * scale, height: 4))
        }
    }

    private func resized(_ layer: CanvasLayer, corner: Int, to point: CGPoint, keepAspect: Bool) -> CanvasLayer {
        let sign = cornerSigns[corner]
        let anchor = CanvasGeometry.worldPoint(CGPoint(x: -sign.x * layer.size.width / 2, y: -sign.y * layer.size.height / 2),
                                               center: layer.center, rotation: layer.rotation)
        let relative = CanvasGeometry.localPoint(point, center: anchor, rotation: layer.rotation)
        var size = CGSize(width: max(12, relative.x * sign.x), height: max(12, relative.y * sign.y))
        if keepAspect {
            let aspect = layer.size.width / layer.size.height
            if size.width / layer.size.width > size.height / layer.size.height { size.height = size.width / aspect }
            else { size.width = size.height * aspect }
        }
        size.width = min(32000, size.width); size.height = min(32000, size.height)
        let center = CanvasGeometry.worldPoint(CGPoint(x: sign.x * size.width / 2, y: sign.y * size.height / 2),
                                               center: anchor, rotation: layer.rotation)
        var updated = layer
        updated.size = size; updated.center = center
        return updated
    }

    override func mouseUp(with event: NSEvent) {
        if rightClickStart != nil { rightMouseUp(with: event); return }
        finishInteraction(clearKeyboard: false)
    }

    private func finishInteraction(clearKeyboard: Bool, commit: Bool = true) {
        guard interaction != nil || rightClickStart != nil || previewLayer != nil || guideX || guideY else {
            if clearKeyboard { spacePressed = false }
            return
        }
        let finalLayer = previewLayer
        let revision = interactionRevision
        let hadPreview = previewLayer != nil
        previewLayer = nil; previewLayerIndex = nil; interactionRevision = nil
        interaction = nil; initialLayer = nil
        rightClickStart = nil; rightClickLayerID = nil; rightClickDidDrag = false
        if clearKeyboard { spacePressed = false }
        guideX = false; guideY = false
        if commit, let finalLayer, let revision {
            store?.commitTransform(finalLayer, expectedRevision: revision)
        }
        if hadPreview { snapshotRevision = nil }
        synchronizeDocument()
        NSCursor.arrow.set(); needsDisplay = true
        updateSelectionToolbar()
    }

    override func keyDown(with event: NSEvent) {
        guard acceptsInteraction else { super.keyDown(with: event); return }
        if event.keyCode == 53, interaction != nil || rightClickStart != nil {
            finishInteraction(clearKeyboard: true, commit: false)
            return
        }
        if interaction != nil || rightClickStart != nil { finishInteraction(clearKeyboard: true) }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": event.modifierFlags.contains(.shift) ? store.redo() : store.undo(); return
            case "d": store.duplicateSelected(); return
            default: super.keyDown(with: event); return
            }
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: store.deleteSelected()
        case 123: store.editSelected { $0.center.x -= step }
        case 124: store.editSelected { $0.center.x += step }
        case 125: store.editSelected { $0.center.y += step }
        case 126: store.editSelected { $0.center.y -= step }
        case 53: store.selectedID = nil
        default:
            if event.charactersIgnoringModifiers?.lowercased() == "q" { resetViewport() }
            else { super.keyDown(with: event) }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, spacePressed {
            spacePressed = false; stopKeyboardPan(); NSCursor.arrow.set()
        }
        else { super.keyUp(with: event) }
    }
    override func resignFirstResponder() -> Bool {
        finishInteraction(clearKeyboard: true)
        return super.resignFirstResponder()
    }

    private func changeZoom(factor: CGFloat, around point: CGPoint) {
        let before = canvasPoint(point)
        zoom = min(12, max(0.2, zoom * factor))
        let after = canvasPoint(point)
        pan.x += (after.x - before.x) * scale; pan.y += (after.y - before.y) * scale
        // The viewport updates immediately; the toolbar percentage does not
        // need to rebuild the SwiftUI workspace for every wheel event.
        zoomPublication?.cancel()
        let update = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.store?.displayedZoom = self.zoom
            self.zoomPublication = nil
            self.needsDisplay = true
            self.updateSelectionToolbar()
        }
        zoomPublication = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: update)
        needsDisplay = true
        updateSelectionToolbar()
    }
    override func magnify(with event: NSEvent) {
        guard acceptsInteraction, bounds.contains(eventPoint(event)), interaction == nil, rightClickStart == nil else { return }
        changeZoom(factor: EditorScroll.pinchZoom(event), around: eventPoint(event))
    }
    override func scrollWheel(with event: NSEvent) {
        guard acceptsInteraction, bounds.contains(eventPoint(event)), interaction == nil, rightClickStart == nil else { return }
        let scroll = EditorScroll(event)
        if let factor = scroll.canvasZoom(settings) {
            changeZoom(factor: factor, around: eventPoint(event))
        } else {
            pan.x += scroll.panDelta.x; pan.y += scroll.panDelta.y
            needsDisplay = true
            updateSelectionToolbar()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canImportDroppedImages else { return [] }
        if sender.draggingPasteboard.types?.contains(EditorMaterialDragSource.type) == true {
            guard let batch = EditorMaterialDragSource.batch(from: sender, in: window),
                  batch.workspace == ProjectOperation.freeCanvas.rawValue,
                  batch.projectID == materialLibrary?.currentProject?.id else { return [] }
            return .copy
        }
        if let payload = paperDragPayload(from: sender.draggingPasteboard) {
            if case .item = payload.node { return .copy }
            return []
        }
        return .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard canImportDroppedImages else { return false }
        if let payload = paperDragPayload(from: sender.draggingPasteboard) {
            return onPaperDrop?(payload) ?? false
        }
        let point = canvasPoint(convert(sender.draggingLocation, from: nil))
        let size = store.document.size
        let clamped = CGPoint(x: min(size.width, max(0, point.x)), y: min(size.height, max(0, point.y)))
        if sender.draggingPasteboard.types?.contains(EditorMaterialDragSource.type) == true {
            guard let materialLibrary, let batch = EditorMaterialDragSource.batch(from: sender, in: window),
                  let urls = batch.urls(in: materialLibrary, for: .freeCanvas) else { return false }
            store.importURLs(urls, at: clamped, projectMode: .append)
            return true
        }
        let paperType = NSPasteboard.PasteboardType("com.aoipic.paper-url")
        let paperURL = sender.draggingPasteboard.data(forType: paperType)
            .flatMap { String(data: $0, encoding: .utf8) }
            .flatMap(URL.init(string:))
        let urls = paperURL.map { [$0] } ??
            (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
        guard !urls.isEmpty else { return false }
        store.importURLs(urls, as: paperURL == nil ? .photo : .paper, at: clamped,
                         paperPlacement: defaultPaperPlacement)
        return true
    }

    private func paperDragPayload(from pasteboard: NSPasteboard) -> PaperLibraryDragPayload? {
        guard let data = pasteboard.data(forType: PaperLibraryDragPayload.type) else { return nil }
        return try? JSONDecoder().decode(PaperLibraryDragPayload.self, from: data)
    }

    private var canImportDroppedImages: Bool {
        isActive && !store.isLoading && !store.isExporting && window?.attachedSheet == nil
    }

    func refreshSelectionToolbar() { updateSelectionToolbar() }

    private func updateSelectionToolbar() {
        guard let store, acceptsInteraction, !store.isLoading, !store.isExporting,
              let layer = previewLayer ?? store.selectedLayer,
              !layer.locked else {
            selectionToolbar?.isHidden = true
            return
        }
        let hasImage = layer.image != nil
        if selectionToolbar == nil || selectionToolbarKind != layer.kind
            || selectionToolbarHasImage != hasImage
            || selectionToolbarPlacement != layer.paperPlacement {
            selectionToolbar?.removeFromSuperview()
            let toolbar = CanvasSelectionToolbar(
                kind: layer.kind, hasImage: hasImage, placement: layer.paperPlacement,
                crop: { [weak self] in self?.performSelectedAction(replace: false) },
                replace: { [weak self] in self?.performSelectedAction(replace: true) },
                delete: { [weak self] in self?.deleteSelectedLayer() },
                fit: { [weak self] in self?.store?.setSelectedPaperPlacement(.contain) },
                fill: { [weak self] in self?.store?.setSelectedPaperPlacement(.cover) },
                rotate: { [weak self] in self?.store?.rotateSelectedPaper90() }
            )
            let hostingView = NSHostingView(rootView: toolbar)
            hostingView.sizingOptions = [.intrinsicContentSize]
            addSubview(hostingView, positioned: .above, relativeTo: nil)
            selectionToolbar = hostingView
            let backingScale = window?.backingScaleFactor ?? 2
            let fittingSize = hostingView.fittingSize
            selectionToolbarSize = CGSize(width: ceil(fittingSize.width * backingScale) / backingScale,
                                          height: ceil(fittingSize.height * backingScale) / backingScale)
            selectionToolbarKind = layer.kind
            selectionToolbarHasImage = hasImage
            selectionToolbarPlacement = layer.paperPlacement
        }
        guard let selectionToolbar else { return }
        let toolbarSize = selectionToolbarSize
        let imageRect = selectionBounds(of: layer)
        let position = SelectedImageToolbarPlacement.position(for: imageRect, in: bounds.size,
                                                               toolbarSize: toolbarSize)
        var frame = CGRect(x: position.x - toolbarSize.width / 2,
                           y: position.y - toolbarSize.height / 2,
                           width: toolbarSize.width, height: toolbarSize.height)
        let handleTargets = selectionHandlePoints(of: layer).map {
            CGRect(x: $0.x - 10, y: $0.y - 10, width: 20, height: 20)
        }
        func collisionArea(_ frame: CGRect) -> CGFloat {
            handleTargets.reduce(0) { area, target in
                let overlap = frame.intersection(target)
                return area + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
        }
        if collisionArea(frame) > 0 {
            for x in [imageRect.maxX + 8, imageRect.minX - 8 - toolbarSize.width] {
                var candidate = frame
                candidate.origin.x = bounds.width >= toolbarSize.width + 16
                    ? min(max(8, x), bounds.width - toolbarSize.width - 8)
                    : (bounds.width - toolbarSize.width) / 2
                if collisionArea(candidate) < collisionArea(frame) { frame = candidate }
            }
        }
        var backingFrame = convertToBacking(frame)
        backingFrame.origin.x.round(.toNearestOrAwayFromZero)
        backingFrame.origin.y.round(.toNearestOrAwayFromZero)
        backingFrame.size.width.round(.up)
        backingFrame.size.height.round(.up)
        selectionToolbar.frame = convertFromBacking(backingFrame)
        selectionToolbar.isHidden = false
    }

    private func selectionHandlePoints(of layer: CanvasLayer) -> [CGPoint] {
        let localPoints = cornerSigns.map {
            CGPoint(x: $0.x * layer.size.width / 2, y: $0.y * layer.size.height / 2)
        } + [CGPoint(x: 0, y: -layer.size.height / 2 - 26 / scale)]
        return localPoints.map {
            CanvasGeometry.worldPoint($0, center: layer.center, rotation: layer.rotation)
        }.map { CGPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) }
    }

    private func selectionBounds(of layer: CanvasLayer) -> CGRect {
        let points = selectionHandlePoints(of: layer)
        let corners = points.prefix(4)
        let minX = corners.map(\.x).min() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let maxY = corners.map(\.y).max() ?? 0
        let imageRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .insetBy(dx: -10, dy: -10)
        // Leave room for the rotation handle above the photo, even when the
        // photo is rotated. The toolbar must not cover its drag target.
        let rotationPoint = points[4]
        let rotationRect = CGRect(x: rotationPoint.x - 10,
                                  y: rotationPoint.y - 10,
                                  width: 20, height: 20)
        return imageRect.union(rotationRect)
    }

    private var editableSelectedLayer: CanvasLayer? {
        guard acceptsInteraction, !store.isLoading, !store.isExporting,
              let layer = store.selectedLayer, !layer.locked else { return nil }
        return layer
    }

    private func performSelectedAction(replace: Bool) {
        guard let layer = editableSelectedLayer else { return }
        if replace { onReplace?(layer) }
        else if layer.kind == .photo { onCrop?(layer) }
    }

    private func deleteSelectedLayer() {
        guard editableSelectedLayer != nil else { return }
        store.deleteSelected()
        updateSelectionToolbar()
    }
}

private struct CanvasSelectionToolbar: View {
    let kind: CanvasLayerKind
    let hasImage: Bool
    let placement: CanvasPaperPlacement?
    var crop: () -> Void
    var replace: () -> Void
    var delete: () -> Void
    var fit: () -> Void
    var fill: () -> Void
    var rotate: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if kind == .photo {
                SelectedImageToolbarButton(symbol: "crop", title: "裁剪与水印",
                                           hint: "裁剪图片或添加水印", action: crop)
            } else if hasImage {
                SelectedImageToolbarMode(first: "完整", second: "铺满",
                                         selected: placement == .contain ? 0 : placement == .cover ? 1 : nil) {
                    if $0 == 0 { fit() } else { fill() }
                }
                .accessibilityLabel("纸张适配")
                .help("完整适配或铺满画布")
                SelectedImageToolbarButton(symbol: "rotate.right", title: "旋转纸张 90 度",
                                           hint: "顺时针旋转纸张 90 度", action: rotate)
            }
            SelectedImageToolbarButton(symbol: "photo.badge.arrow.down",
                                       title: kind == .photo ? "替换照片" : "替换纸张",
                                       hint: kind == .photo ? "切换图片" : "替换这张纸张", action: replace)
            SelectedImageToolbarButton(symbol: "trash",
                                       title: kind == .photo ? "删除照片" : "删除纸张",
                                       hint: kind == .photo ? "从画布中删除图片" : "删除这张纸张",
                                       destructive: true, action: delete)
        }
        .modifier(SelectedImageToolbarChrome())
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .photo ? "所选照片快捷操作" : "所选纸张快捷操作")
    }
}

@MainActor final class CanvasLayerMenu: NSMenu {
    private weak var store: CanvasStore?
    private let layerID: UUID
    private let onCrop: (CanvasLayer) -> Void
    private let onReplace: (CanvasLayer) -> Void

    init(layer: CanvasLayer, store: CanvasStore,
         onCrop: @escaping (CanvasLayer) -> Void, onReplace: @escaping (CanvasLayer) -> Void) {
        self.store = store; layerID = layer.id; self.onCrop = onCrop; self.onReplace = onReplace
        super.init(title: "")
        autoenablesItems = false
        if layer.kind == .photo {
            addItem(withTitle: "裁剪与水印…", action: #selector(cropPhoto), keyEquivalent: "")
            addItem(withTitle: "替换照片…", action: #selector(replacePhoto), keyEquivalent: "")
        } else {
            if layer.image != nil {
                addItem(withTitle: "完整适配", action: #selector(fitPaper), keyEquivalent: "")
                addItem(withTitle: "铺满画布", action: #selector(fillPaper), keyEquivalent: "")
                addItem(withTitle: "顺时针旋转 90 度", action: #selector(rotatePaper), keyEquivalent: "")
            }
            addItem(withTitle: "替换纸张…", action: #selector(replacePaper), keyEquivalent: "")
        }
        addItem(withTitle: "删除", action: #selector(deleteLayer), keyEquivalent: "")
        items.forEach { item in item.target = self; item.isEnabled = canMutate }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var currentLayer: CanvasLayer? { store?.document.layers.first { $0.id == layerID } }
    private var canMutate: Bool {
        guard let store, let layer = currentLayer else { return false }
        return !layer.locked && !store.isLoading && !store.isExporting
    }

    @objc private func cropPhoto() {
        guard canMutate, let layer = currentLayer, layer.kind == .photo else { return }
        store?.selectedID = layer.id
        onCrop(layer)
    }

    @objc private func replacePhoto() {
        guard canMutate, let layer = currentLayer, layer.kind == .photo else { return }
        store?.selectedID = layer.id
        onReplace(layer)
    }

    @objc private func fitPaper() {
        guard canMutate, currentLayer?.kind == .paper else { return }
        store?.selectedID = layerID
        store?.setSelectedPaperPlacement(.contain)
    }

    @objc private func fillPaper() {
        guard canMutate, currentLayer?.kind == .paper else { return }
        store?.selectedID = layerID
        store?.setSelectedPaperPlacement(.cover)
    }

    @objc private func rotatePaper() {
        guard canMutate, currentLayer?.kind == .paper else { return }
        store?.selectedID = layerID
        store?.rotateSelectedPaper90()
    }

    @objc private func replacePaper() {
        guard canMutate, let layer = currentLayer, layer.kind == .paper else { return }
        store?.selectedID = layer.id
        onReplace(layer)
    }

    @objc private func deleteLayer() {
        guard canMutate, let store, let layer = currentLayer else { return }
        store.selectedID = layer.id
        store.deleteSelected()
    }
}
