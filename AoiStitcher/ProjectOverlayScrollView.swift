import AppKit
import SwiftUI

enum ProjectScrollThumbStyle {
    case standard
    case materialSidebar
}

/// The library's scrollbars use overlay geometry even when macOS prefers legacy tracks.
class ProjectOverlayScrollView: NSScrollView {
    private var overlayStyle: ProjectOverlayScrollbarStyle?
    private var hoverTracking: NSTrackingArea?

    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollerStyle = .overlay
        overlayStyle = ProjectOverlayScrollbarStyle(scrollView: self)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        scrollerStyle = .overlay
        overlayStyle = ProjectOverlayScrollbarStyle(scrollView: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        flashScrollers()
        super.mouseEntered(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        overlayStyle?.apply()
    }
}

/// Keep AppKit's native knob dragging and accessibility, drawing only a narrow thumb.
private final class ProjectOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var isOpaque: Bool { false }
    var thumbStyle: ProjectScrollThumbStyle = .standard {
        didSet { if oldValue != thumbStyle { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        guard isEnabled, knobProportion < 1 else { return }
        var thumb = rect(for: .knob)
        guard thumb.width > 0, thumb.height > 0 else { return }
        let isVertical = bounds.height > bounds.width
        let isMaterialSidebar = isVertical && thumbStyle == .materialSidebar
        let highContrast = isMaterialSidebar && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let thickness: CGFloat = isMaterialSidebar ? (highContrast ? 4.5 : 3.5) : 5
        let endInset: CGFloat = isMaterialSidebar ? 3 : 1
        let radius = thickness / 2
        // Only shrink the painted thumb. AppKit still uses the full knob for mouse dragging.
        if isVertical {
            thumb = CGRect(x: bounds.midX - radius, y: thumb.minY + endInset,
                           width: thickness, height: max(0, thumb.height - 2 * endInset))
        } else {
            thumb = CGRect(x: thumb.minX + endInset, y: bounds.midY - radius,
                           width: max(0, thumb.width - 2 * endInset), height: thickness)
        }
        guard !thumb.isEmpty else { return }
        let tint = isMaterialSidebar
            ? AppPalette.nsSecondaryText.withAlphaComponent(highContrast ? 0.82 : 0.55)
            : NSColor.labelColor.withAlphaComponent(0.36)
        tint.setFill()
        NSBezierPath(roundedRect: thumb, xRadius: radius, yRadius: radius).fill()
    }
}

/// Scoped to one scroll view; no application-wide appearance changes.
private final class ProjectOverlayScrollbarStyle {
    private weak var scrollView: NSScrollView?
    var verticalThumbStyle: ProjectScrollThumbStyle
    private let previousStyle: NSScroller.Style
    private let previousAutohides: Bool
    private let previousVerticalScroller: NSScroller?
    private let previousHorizontalScroller: NSScroller?
    private weak var installedVerticalScroller: NSScroller?
    private weak var installedHorizontalScroller: NSScroller?
    private var boundsObservation: NSObjectProtocol?
    private var styleObservation: NSKeyValueObservation?
    private var lastOrigin: CGPoint?
    private var applying = false

    init(scrollView: NSScrollView, verticalThumbStyle: ProjectScrollThumbStyle = .standard) {
        self.scrollView = scrollView
        self.verticalThumbStyle = verticalThumbStyle
        previousStyle = scrollView.scrollerStyle
        previousAutohides = scrollView.autohidesScrollers
        previousVerticalScroller = scrollView.verticalScroller
        previousHorizontalScroller = scrollView.horizontalScroller
        apply()
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObservation = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            guard let self, let scrollView = self.scrollView else { return }
            let origin = scrollView.contentView.bounds.origin
            if let previous = self.lastOrigin, previous != origin { scrollView.flashScrollers() }
            self.lastOrigin = origin
        }
        // AppKit may react to the system's "Show scroll bars" preference after installation.
        styleObservation = scrollView.observe(\.scrollerStyle, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.apply() }
        }
    }

    deinit {
        if let boundsObservation { NotificationCenter.default.removeObserver(boundsObservation) }
        styleObservation?.invalidate()
    }

    func apply() {
        guard let scrollView, !applying else { return }
        applying = true
        defer { applying = false }
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
        if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
        let hasVertical = scrollView.hasVerticalScroller
        let hasHorizontal = scrollView.hasHorizontalScroller
        if !(scrollView.verticalScroller is ProjectOverlayScroller) {
            scrollView.verticalScroller = ProjectOverlayScroller(frame: CGRect(x: 0, y: 0, width: 12, height: 100))
            installedVerticalScroller = scrollView.verticalScroller
        }
        (scrollView.verticalScroller as? ProjectOverlayScroller)?.thumbStyle = verticalThumbStyle
        if !(scrollView.horizontalScroller is ProjectOverlayScroller) {
            scrollView.horizontalScroller = ProjectOverlayScroller(frame: CGRect(x: 0, y: 0, width: 100, height: 12))
            installedHorizontalScroller = scrollView.horizontalScroller
        }
        if scrollView.hasVerticalScroller != hasVertical { scrollView.hasVerticalScroller = hasVertical }
        if scrollView.hasHorizontalScroller != hasHorizontal { scrollView.hasHorizontalScroller = hasHorizontal }
        if scrollView.verticalScroller?.controlSize != .small { scrollView.verticalScroller?.controlSize = .small }
        if scrollView.horizontalScroller?.controlSize != .small { scrollView.horizontalScroller?.controlSize = .small }
    }

    func restore() {
        styleObservation?.invalidate()
        styleObservation = nil
        if let boundsObservation {
            NotificationCenter.default.removeObserver(boundsObservation)
            self.boundsObservation = nil
        }
        guard let scrollView else { return }
        let hasVertical = scrollView.hasVerticalScroller
        let hasHorizontal = scrollView.hasHorizontalScroller
        if scrollView.verticalScroller === installedVerticalScroller {
            scrollView.verticalScroller = previousVerticalScroller
        }
        if scrollView.horizontalScroller === installedHorizontalScroller {
            scrollView.horizontalScroller = previousHorizontalScroller
        }
        scrollView.hasVerticalScroller = hasVertical
        scrollView.hasHorizontalScroller = hasHorizontal
        scrollView.scrollerStyle = previousStyle
        scrollView.autohidesScrollers = previousAutohides
        self.scrollView = nil
    }
}

extension View {
    /// Apply to the content *inside* a SwiftUI ScrollView, not to the scroll container.
    func projectOverlayScrollbars(verticalThumbStyle: ProjectScrollThumbStyle = .standard) -> some View {
        background(ProjectOverlayScrollbarReader(verticalThumbStyle: verticalThumbStyle).allowsHitTesting(false))
    }
}

private struct ProjectOverlayScrollbarReader: NSViewRepresentable {
    let verticalThumbStyle: ProjectScrollThumbStyle

    func makeNSView(context: Context) -> ProjectOverlayScrollbarReaderView {
        let view = ProjectOverlayScrollbarReaderView()
        view.verticalThumbStyle = verticalThumbStyle
        return view
    }

    func updateNSView(_ view: ProjectOverlayScrollbarReaderView, context: Context) {
        view.verticalThumbStyle = verticalThumbStyle
        view.scheduleAttach()
    }

    static func dismantleNSView(_ view: ProjectOverlayScrollbarReaderView, coordinator: ()) {
        view.disconnect()
    }
}

private final class ProjectOverlayScrollbarReaderView: NSView {
    var verticalThumbStyle: ProjectScrollThumbStyle = .standard
    private weak var styledScrollView: NSScrollView?
    private var style: ProjectOverlayScrollbarStyle?
    private var hoverTracking: NSTrackingArea?
    private var attachmentScheduled = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { disconnect() } else { scheduleAttach() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        scheduleAttach()
    }

    func scheduleAttach() {
        guard !attachmentScheduled else { return }
        attachmentScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.attachmentScheduled = false
            guard self.window != nil, let scroll = self.enclosingScrollView else { return }
            if self.styledScrollView !== scroll {
                self.style?.restore()
                self.style = ProjectOverlayScrollbarStyle(scrollView: scroll, verticalThumbStyle: self.verticalThumbStyle)
                self.styledScrollView = scroll
            } else {
                self.style?.verticalThumbStyle = self.verticalThumbStyle
                self.style?.apply()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) { styledScrollView?.flashScrollers() }

    func disconnect() {
        style?.restore()
        style = nil
        styledScrollView = nil
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        hoverTracking = nil
    }
}
