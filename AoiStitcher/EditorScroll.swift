import AppKit

/// Use the live editors' device detection, direction and sensitivity in the
/// practice area as well. A nil zoom factor means the event should pan.
struct EditorScroll {
    static let rightDragThreshold: CGFloat = 5

    static func pinchZoom(_ event: NSEvent) -> CGFloat {
        max(0.1, 1 + event.magnification)
    }

    let horizontal: CGFloat
    let vertical: CGFloat
    let precise: Bool
    let continuous: Bool

    var panDelta: CGPoint {
        let factor: CGFloat = precise ? 1 : 10
        return CGPoint(x: horizontal * factor, y: vertical * factor)
    }

    /// A vertical mouse wheel follows the length of a horizontal stitch.
    /// Two-finger gestures keep their physical direction on both axes.
    func stitchPanDelta(for direction: LongStitchDirection) -> CGPoint {
        let delta = panDelta
        guard !continuous, !direction.isVertical, delta.x == 0 else { return delta }
        return CGPoint(x: delta.y, y: 0)
    }

    var gridZoom: CGFloat { exp(vertical * (precise ? 0.008 : 0.04)) }

    func canvasZoom(_ settings: CanvasInteractionSettings) -> CGFloat? {
        let behavior = continuous ? settings.gestureBehavior : settings.wheelBehavior
        guard behavior == .zoom else { return nil }
        return zoomFactor(settings)
    }

    fileprivate func zoomFactor(_ settings: CanvasInteractionSettings) -> CGFloat {
        let sensitivity = settings.zoomSensitivity.isFinite ? min(3, max(0.25, settings.zoomSensitivity)) : 1
        let direction: CGFloat = settings.reverseZoom ? -1 : 1
        let exponent = vertical * (precise ? 0.008 : 0.08) * sensitivity * direction
        return exp(min(2, max(-2, exponent)))
    }
}

/// One right-button sequence, shared by the stitch editor and its practice view.
/// A wheel turn takes over until mouse-up so a later drag can't reuse the
/// pre-zoom origin. Keyboard pan mode still permits the wheel shortcut.
struct LongStitchRightPress {
    let start: CGPoint
    let origin: CGPoint
    private(set) var dragging = false
    private var zooming = false

    init?(at point: CGPoint, origin: CGPoint, input: CanvasInteractionSettings) {
        guard input.panMode == .rightMouse || input.wheelBehavior == .pan else { return nil }
        start = point
        self.origin = origin
    }

    mutating func pan(to point: CGPoint, input: CanvasInteractionSettings) -> Bool {
        guard input.panMode == .rightMouse, !zooming else { return false }
        if !dragging && hypot(point.x - start.x, point.y - start.y) < EditorScroll.rightDragThreshold {
            return false
        }
        dragging = true
        return true
    }

    mutating func zoom(_ scroll: EditorScroll, input: CanvasInteractionSettings) -> CGFloat? {
        guard input.wheelBehavior == .pan, !scroll.continuous, scroll.vertical != 0 else { return nil }
        zooming = true
        dragging = false
        return scroll.zoomFactor(input)
    }
}

extension EditorScroll {
    init(_ event: NSEvent) {
        horizontal = event.scrollingDeltaX
        vertical = event.scrollingDeltaY
        precise = event.hasPreciseScrollingDeltas
        // Touch mice can produce precise deltas without a gesture phase.
        continuous = precise && (event.phase != [] || event.momentumPhase != [])
    }
}
