import AppKit
import SwiftUI

/// An isolated, disposable mini canvas. It only knows about the chosen controls
/// and two drawn pictures. It has no references to projects or editor stores.
struct GuidePractice: View {
    let tool: GuideTool
    @State private var feedback: String?
    @State private var sampleID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("动手试一试").font(.headline)
                Spacer()
                Button("重置示例") {
                    feedback = nil
                    sampleID = UUID()
                }
                .buttonStyle(SettingsLink())
            }
            PracticeHost(tool: tool) { feedback = $0 }
                .id(sampleID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("示例图片")
                .accessibilityHint(tool.actions)
            HStack(spacing: 6) {
                Image(systemName: feedback == nil ? "hand.draw" : "checkmark.circle.fill")
                    .frame(width: 17, height: 18)
                    .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text(feedback ?? "在示例上拖动或缩放").font(.callout.weight(.medium))
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: feedback)
            Text(tool.actions).settingsNote().lineSpacing(2)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
        }
        .padding(16)
        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border).allowsHitTesting(false) }
        .onChange(of: tool) { _, _ in feedback = nil }
    }
}

private struct PracticeHost: NSViewRepresentable {
    let tool: GuideTool
    let feedback: (String) -> Void
    func makeNSView(context: Context) -> GuidePracticeSurface {
        GuidePracticeSurface(tool: tool, feedback: feedback)
    }

    func updateNSView(_ view: GuidePracticeSurface, context: Context) {
        view.tool = tool
    }

    static func dismantleNSView(_ view: GuidePracticeSurface, coordinator: Void) { view.disconnect() }
}

final class GuidePracticeSurface: NSView {
    private enum Drag { case pan, move, swap }
    private var drag: Drag?
    private var waitingForRightDrag = false
    private var stitchPress: LongStitchRightPress?
    private var previous = CGPoint.zero
    private var keyboardMonitor: Any?
    private var focusObserver: NSObjectProtocol?
    private var spaceHeld = false
    private var selection = 0
    private var target: Int?
    private let feedback: (String) -> Void
    private(set) var reversed = false
    private(set) var zoom: CGFloat = 1
    private(set) var pan = CGPoint.zero
    private(set) var offsets = [CGPoint.zero, .zero]
    private(set) var scales: [CGFloat] = [1.4, 1.4]

    var tool: GuideTool {
        didSet {
            guard tool != oldValue else { return }
            clearGesture()
            needsDisplay = true
        }
    }

    init(tool: GuideTool, feedback: @escaping (String) -> Void) {
        self.tool = tool
        self.feedback = feedback
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disconnect()
        guard let window else { return }
        // Space can be pressed before the first click. Only intercept it while
        // the pointer is over this sample in this sheet, never in another editor.
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handlePanKey(event)
        }
        focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                               object: window, queue: .main) { [weak self] _ in
            self?.clearGesture()
        }
    }

    func handlePanKey(_ event: NSEvent) -> NSEvent? {
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              !isHiddenOrHasHiddenAncestor, event.window === window || event.window == nil else { return event }
        if event.type == .keyDown, tool.workspace != .gridCollage,
           event.charactersIgnoringModifiers?.lowercased() == "q",
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
           bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            guard drag == nil else { return nil }
            clearGesture()
            zoom = 1
            pan = .zero
            feedback("已适合窗口")
            return nil
        }
        guard tool.input.panMode == .keyboard else { return event }
        let key = tool.input.panKey
        if event.type == .flagsChanged {
            if key != .space, !event.modifierFlags.contains(key.modifierFlags), drag == .pan {
                clearGesture()
            }
            return event
        }
        guard key == .space, event.keyCode == 49 else { return event }
        if event.type == .keyUp, spaceHeld {
            spaceHeld = false
            if drag == .pan { clearGesture() }
            return nil
        }
        guard event.type == .keyDown, !event.modifierFlags.contains(.command),
              !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
              spaceHeld || bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        else { return event }
        spaceHeld = true
        return nil
    }

    func disconnect() {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor); self.keyboardMonitor = nil }
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver); self.focusObserver = nil }
        clearGesture()
    }

    private func clearGesture() {
        spaceHeld = false
        waitingForRightDrag = false
        stitchPress = nil
        drag = nil
        target = nil
        needsDisplay = true
    }

    private var paper: CGRect {
        let size: CGSize
        switch tool.workspace {
        case .gridCollage: return bounds.insetBy(dx: 11, dy: 14)
        case .freeCanvas: size = CGSize(width: bounds.width * 0.86, height: bounds.height * 0.8)
        case .longStitch: size = CGSize(width: bounds.width * 0.75, height: bounds.height * 0.94)
        }
        let width = size.width * zoom, height = size.height * zoom
        return CGRect(x: bounds.midX + pan.x - width / 2, y: bounds.midY + pan.y - height / 2,
                      width: width, height: height)
    }

    private func frameForPicture(_ index: Int) -> CGRect {
        let box = paper.insetBy(dx: 5 * zoom, dy: 5 * zoom)
        switch tool.workspace {
        case .gridCollage:
            let width = (box.width - 5) / 2
            return CGRect(x: index == 0 ? box.minX : box.maxX - width, y: box.minY, width: width, height: box.height)
        case .freeCanvas:
            return CGRect(x: box.minX + box.width * (index == 0 ? 0.035 : 0.405) + offsets[index].x * zoom,
                          y: box.minY + box.height * (index == 0 ? 0.05 : 0.27) + offsets[index].y * zoom,
                          width: box.width * 0.56, height: box.height * 0.68)
        case .longStitch:
            let height = (box.height - 5 * zoom) / 2
            return CGRect(x: box.minX, y: index == 0 ? box.minY : box.maxY - height, width: box.width, height: height)
        }
    }

    private func hit(_ p: CGPoint) -> Int? {
        guard paper.contains(p) else { return nil }
        return [1, 0].first { frameForPicture($0).contains(p) }
    }

    override func mouseDown(with event: NSEvent) { begin(event, right: false) }
    override func rightMouseDown(with event: NSEvent) { begin(event, right: true) }

    private func begin(_ event: NSEvent, right: Bool) {
        if right && tool.workspace == .longStitch {
            guard drag == nil else { return }
            previous = convert(event.locationInWindow, from: nil)
            stitchPress = LongStitchRightPress(at: previous, origin: pan, input: tool.input)
            return
        }
        guard stitchPress == nil else { return }
        drag = nil
        target = nil
        previous = convert(event.locationInWindow, from: nil)
        let key = tool.input.panKey
        let panRequested = tool.input.panMode == .rightMouse ? right
            : !right && (key == .space ? spaceHeld : event.modifierFlags.contains(key.modifierFlags))
        let picture = hit(previous)
        if let picture { selection = picture }
        if panRequested, picture != nil || tool.workspace != .gridCollage {
            waitingForRightDrag = right && tool.workspace != .gridCollage
            drag = .pan
        } else if !right, picture != nil {
            drag = tool.workspace == .freeCanvas ? .move : .swap
        } else { return }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) { updateDrag(event) }
    override func rightMouseDragged(with event: NSEvent) {
        guard tool.workspace == .longStitch else { updateDrag(event); return }
        let point = convert(event.locationInWindow, from: nil)
        guard stitchPress?.pan(to: point, input: tool.input) == true else { return }
        shift(CGPoint(x: point.x - previous.x, y: point.y - previous.y))
        previous = point
    }

    private func updateDrag(_ event: NSEvent) {
        guard let drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: p.x - previous.x, y: p.y - previous.y)
        if drag == .pan, waitingForRightDrag {
            guard hypot(delta.x, delta.y) >= EditorScroll.rightDragThreshold else { return }
            waitingForRightDrag = false
        }
        previous = p
        switch drag {
        case .pan where tool.workspace != .gridCollage:
            shift(delta)
        case .pan, .move:
            let i = selection
            let limit = tool.workspace == .freeCanvas ? CGFloat(0.44) : (scales[i] - 1) / 2
            let box = frameForPicture(i)
            let candidate = CGPoint(x: offsets[i].x + delta.x / zoom, y: offsets[i].y + delta.y / zoom)
            offsets[i] = bounded(candidate, x: box.width * limit / zoom, y: box.height * limit / zoom)
            feedback(tool.workspace == .freeCanvas ? "照片已移动" : "取景已调整")
        case .swap:
            target = hit(p).flatMap { $0 == selection ? nil : $0 }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if drag == .swap, let index = hit(convert(event.locationInWindow, from: nil)), index != selection {
            reversed.toggle()
            offsets.swapAt(0, 1)
            scales.swapAt(0, 1)
            selection = index
            feedback(tool.workspace == .gridCollage ? "照片已交换" : "顺序已调整")
        }
        drag = nil
        target = nil
        needsDisplay = true
    }

    override func rightMouseUp(with event: NSEvent) {
        if tool.workspace == .longStitch { stitchPress = nil }
        else { mouseUp(with: event) }
    }

    private func bounded(_ value: CGPoint, x: CGFloat, y: CGFloat) -> CGPoint {
        CGPoint(x: min(x, max(-x, value.x)), y: min(y, max(-y, value.y)))
    }

    private func shift(_ delta: CGPoint) {
        pan = bounded(CGPoint(x: pan.x + delta.x, y: pan.y + delta.y),
                      x: paper.width * 0.45, y: paper.height * 0.45)
        needsDisplay = true
        feedback("画布已移动")
    }

    private func magnify(_ factor: CGFloat, at point: CGPoint) {
        if tool.workspace == .gridCollage {
            guard let index = hit(point) else { return }
            selection = index
            scales[index] = min(4, max(1, scales[index] * factor))
            let limit = (scales[index] - 1) / 2
            let frame = frameForPicture(index)
            offsets[index] = bounded(offsets[index], x: frame.width * limit, y: frame.height * limit)
            feedback("照片缩放至 \(Int((scales[index] * 100).rounded()))%")
        } else {
            let before = zoom
            zoom = min(4, max(0.5, zoom * factor))
            let ratio = zoom / before
            pan = bounded(CGPoint(x: pan.x * ratio + (point.x - bounds.midX) * (1 - ratio),
                                  y: pan.y * ratio + (point.y - bounds.midY) * (1 - ratio)),
                          x: paper.width * 0.45, y: paper.height * 0.45)
            feedback("画布缩放至 \(Int((zoom * 100).rounded()))%")
        }
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        guard drag == nil, stitchPress == nil else { return }
        magnify(EditorScroll.pinchZoom(event), at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard drag == nil else { return }
        let scroll = EditorScroll(event)
        if stitchPress != nil {
            if let factor = stitchPress?.zoom(scroll, input: tool.input) {
                magnify(factor, at: convert(event.locationInWindow, from: nil))
            }
            return
        }
        let factor: CGFloat?
        switch tool.workspace {
        case .gridCollage: factor = scroll.gridZoom
        case .freeCanvas, .longStitch: factor = scroll.canvasZoom(tool.input)
        }
        if let factor { magnify(factor, at: convert(event.locationInWindow, from: nil)) }
        else { shift(scroll.panDelta) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 30, bounds.height > 40, let ctx = NSGraphicsContext.current?.cgContext else { return }
        AppPalette.nsBackground.setFill()
        bounds.fill()
        AppPalette.nsBorder.setFill()
        for y in stride(from: CGFloat(7), to: bounds.height, by: 12) {
            for x in stride(from: CGFloat(7), to: bounds.width, by: 12) {
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
            }
        }
        ctx.saveGState()
        ctx.clip(to: paper)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(paper)
        for i in 0..<2 {
            let frame = frameForPicture(i)
            let scale = tool.workspace == .gridCollage ? scales[i] : 1
            let offset = tool.workspace == .gridCollage ? offsets[i] : .zero
            if tool.workspace == .freeCanvas {
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(frame.insetBy(dx: -3, dy: -3))
            }
            ctx.saveGState()
            ctx.clip(to: frame)
            ctx.translateBy(x: frame.midX + offset.x, y: frame.midY + offset.y)
            ctx.scaleBy(x: scale, y: scale)
            drawLandscape(in: ctx, size: frame.size, sunset: (i == 1) != reversed)
            ctx.restoreGState()
            if target == i || (selection == i && drag != nil) {
                ctx.setStrokeColor(AppPalette.nsAccent.cgColor)
                ctx.stroke(frame.insetBy(dx: 1.5, dy: 1.5), width: 3)
            }
        }
        ctx.restoreGState()
    }

    private func drawLandscape(in c: CGContext, size: CGSize, sunset: Bool) {
        let w = size.width, h = size.height
        func color(_ rgb: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * (x - 0.5), y: h * (y - 0.5)) }
        func ridge(_ rgb: UInt32, _ vertices: [(CGFloat, CGFloat)]) {
            c.move(to: point(0, 1))
            for (x, y) in vertices { c.addLine(to: point(x, y)) }
            c.addLine(to: point(1, 1))
            c.setFillColor(color(rgb))
            c.fillPath()
        }
        let sky = sunset ? [color(0xDC7991), color(0xFFDC98)] : [color(0x5EACDF), color(0xD5F3F2)]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sky as CFArray, locations: nil) {
            c.drawLinearGradient(gradient, start: point(0, 0), end: point(0, 0.7), options: [.drawsAfterEndLocation])
        }
        let sun = point(sunset ? 0.67 : 0.33, sunset ? 0.39 : 0.31)
        let radius = min(w, h) * (sunset ? 0.136 : 0.09)
        c.setFillColor(color(sunset ? 0xFFF0BB : 0xFFFCF1))
        c.fillEllipse(in: CGRect(x: sun.x - radius, y: sun.y - radius, width: 2 * radius, height: 2 * radius))
        if sunset {
            ridge(0xD77864, [(0, 0.4), (0.31, 0.56), (0.52, 0.5), (0.7, 0.58), (1, 0.38)])
            ridge(0x954664, [(0, 0.45), (0.21, 0.54), (0.44, 0.62), (0.77, 0.67), (1, 0.52)])
            ridge(0x603963, [(0, 0.8), (0.44, 0.71), (0.73, 0.62), (1, 0.6)])
            ridge(0x332B55, [(0, 0.58), (0.34, 0.7), (0.65, 0.79), (1, 0.86)])
        } else {
            ridge(0x779AB7, [(0, 0.55), (0.24, 0.42), (0.37, 0.53), (0.65, 0.27), (1, 0.62)])
            c.setFillColor(color(0xF7FFFF))
            c.addLines(between: [point(0.51, 0.4), point(0.65, 0.27), point(0.79, 0.41),
                                 point(0.66, 0.36), point(0.62, 0.41), point(0.6, 0.37)])
            c.fillPath()
            ridge(0x317C90, [(0, 0.45), (0.36, 0.59), (0.72, 0.64), (1, 0.47)])
            ridge(0x48A5B2, [(0, 0.65), (1, 0.65)])
            ridge(0x175568, [(0, 0.57), (0.24, 0.66), (0.43, 0.7), (0, 0.75), (0, 1)])
            ridge(0x154755, [(0, 0.96), (0.63, 0.79), (0.8, 0.74), (1, 0.61)])
        }
    }
}
