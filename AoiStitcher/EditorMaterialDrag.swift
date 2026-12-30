import AppKit
import SwiftUI
import Combine

/// One local drag contains an ordered batch, not one file provider per thumbnail.
/// Only the active session's library can resolve its IDs to original files.
struct EditorMaterialBatch: Equatable {
    let projectID: UUID
    let workspace: String
    let assetIDs: [UUID]

    func urls(in library: ProjectLibraryStore, for operation: ProjectOperation) -> [URL]? {
        guard operation.rawValue == workspace, let document = library.currentProject,
              document.id == projectID, !library.isImporting, !library.isRepairing,
              !assetIDs.isEmpty, Set(assetIDs).count == assetIDs.count else { return nil }
        let assets = Dictionary(uniqueKeysWithValues: document.activeAssets.map { ($0.id, $0) })
        let urls = assetIDs.compactMap { assets[$0].map(library.assetURL) }
        return urls.count == assetIDs.count ? urls : nil
    }
}

/// A dedicated type keeps material drags independent of Finder drops, canvas
/// swaps, the paper library and the project manager's move/reorder gestures.
class EditorMaterialDragSource: NSView, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("com.aoistitcher.editor-materials")
    static let activeWorkspace = CurrentValueSubject<String?, Never>(nil)
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    var makeBatch: (() -> EditorMaterialBatch?)?
    var thumbnail: NSImage?
    private var start: CGPoint?
    private var activeBatch: EditorMaterialBatch?
    private var token: String?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if makeBatch != nil { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        guard start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?(event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
              let batch = makeBatch?(), !batch.assetIDs.isEmpty, window != nil else { return }
        self.start = nil
        let boardItem = NSPasteboardItem()
        let nonce = UUID().uuidString
        boardItem.setString(nonce, forType: Self.type)
        token = nonce
        activeBatch = batch
        let item = NSDraggingItem(pasteboardWriter: boardItem)
        let image = Self.preview(thumbnail, count: batch.assetIDs.count)
        item.setDraggingFrame(CGRect(x: point.x - 24, y: point.y - 24,
                                    width: image.size.width, height: image.size.height), contents: image)
        Self.activeWorkspace.send(batch.workspace)
        beginMaterialDragging(item, event: event)
    }

    func beginMaterialDragging(_ item: NSDraggingItem, event: NSEvent) {
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    private static func preview(_ thumbnail: NSImage?, count: Int) -> NSImage {
        let size = CGSize(width: 112, height: 50)
        return NSImage(size: size, flipped: false) { rect in
            AppPalette.nsSurface.setFill()
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
            path.fill()
            AppPalette.nsAccent.setStroke()
            path.stroke()
            if let thumbnail {
                let scale = 40 / max(1, max(thumbnail.size.width, thumbnail.size.height))
                let w = thumbnail.size.width * scale, h = thumbnail.size.height * scale
                thumbnail.draw(in: CGRect(x: 25 - w / 2, y: 25 - h / 2, width: w, height: h))
            } else {
                NSImage(systemSymbolName: "photo.stack", accessibilityDescription: nil)?
                    .draw(in: CGRect(x: 12, y: 14, width: 26, height: 22))
            }
            ("\(count) 张" as NSString).draw(at: NSPoint(x: 51, y: 17),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                 .foregroundColor: AppPalette.nsText])
            return true
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        finishMaterialDragging()
    }

    func finishMaterialDragging() {
        activeBatch = nil
        token = nil
        Self.activeWorkspace.send(nil)
    }

    static func batch(from sender: NSDraggingInfo, in window: NSWindow?) -> EditorMaterialBatch? {
        guard let window, let source = sender.draggingSource as? EditorMaterialDragSource,
              source.window === window, let token = source.token,
              sender.draggingPasteboard.string(forType: type) == token else { return nil }
        return source.activeBatch
    }
}

struct EditorMaterialHandle: NSViewRepresentable {
    var thumbnail: NSImage?
    let onClick: (NSEvent.ModifierFlags) -> Void
    let makeBatch: () -> EditorMaterialBatch?

    func makeNSView(context: Context) -> EditorMaterialDragSource { EditorMaterialDragSource() }
    func updateNSView(_ view: EditorMaterialDragSource, context: Context) {
        view.onClick = onClick
        view.makeBatch = makeBatch
        view.thumbnail = thumbnail
    }
}

/// Register the full canvas only for this tool's local material drags.
/// Other gestures and drops still reach the underlying editor and individual slots.
struct EditorMaterialDestination: NSViewRepresentable {
    let operation: ProjectOperation
    let isActive: Bool
    let library: ProjectLibraryStore
    let onDrop: ([URL]) -> Void

    func makeNSView(context: Context) -> EditorMaterialDropView { EditorMaterialDropView() }
    func updateNSView(_ view: EditorMaterialDropView, context: Context) {
        view.library = library
        view.onDrop = onDrop
        view.operation = isActive ? operation : nil
    }
    static func dismantleNSView(_ view: EditorMaterialDropView, coordinator: ()) {
        view.operation = nil
        view.onDrop = nil
    }
}

final class EditorMaterialDropView: NSView {
    weak var library: ProjectLibraryStore?
    var onDrop: (([URL]) -> Void)?
    var operation: ProjectOperation? {
        didSet { if oldValue != operation { updateRegistration(EditorMaterialDragSource.activeWorkspace.value) } }
    }
    private var observer: AnyCancellable?
    private var targeted = false { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        observer = EditorMaterialDragSource.activeWorkspace.sink { [weak self] in self?.updateRegistration($0) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateRegistration(_ workspace: String?) {
        if let operation, operation.rawValue == workspace {
            registerForDraggedTypes([EditorMaterialDragSource.type])
        } else {
            unregisterDraggedTypes()
            targeted = false
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        registeredDraggedTypes.isEmpty ? nil : super.hitTest(point)
    }
    override func draw(_ rect: NSRect) {
        guard targeted else { return }
        AppPalette.nsAccent.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
        path.lineWidth = 3
        path.stroke()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let operation, let batch = EditorMaterialDragSource.batch(from: sender, in: window),
              batch.workspace == operation.rawValue, batch.projectID == library?.currentProject?.id,
              window?.attachedSheet == nil else { return [] }
        targeted = true
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { targeted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { targeted = false }
        guard let operation, let library, let onDrop, window?.attachedSheet == nil,
              let batch = EditorMaterialDragSource.batch(from: sender, in: window),
              let urls = batch.urls(in: library, for: operation) else { return false }
        onDrop(urls)
        return true
    }
}
