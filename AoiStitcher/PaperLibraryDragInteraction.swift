import AppKit
import SwiftUI

enum PaperLibraryDragNode: Codable, Equatable {
    case folder(UUID)
    case item(UUID)
}

enum PaperLibraryDropFeedback: Equatable {
    case root
    case insideFolder(UUID)
}

struct PaperLibraryDragPayload: Codable {
    static let type = NSPasteboard.PasteboardType("com.aoipic.paper-library-node")
    let node: PaperLibraryDragNode
    let directory: URL

    func pasteboardItem() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(self) { item.setData(data, forType: Self.type) }
        return item
    }

    static func read(from pasteboard: NSPasteboard, library: PaperLibraryStore) -> PaperLibraryDragNode? {
        guard let data = pasteboard.data(forType: type),
              let payload = try? JSONDecoder().decode(Self.self, from: data),
              payload.directory.standardizedFileURL == library.directory else { return nil }
        guard case .item(let id) = payload.node, library.items.contains(where: { $0.id == id }) else { return nil }
        return payload.node
    }
}

struct PaperLibraryDropDestination {
    enum Target { case root, folder(UUID), breadcrumbFolder(UUID), item(UUID) }
    let target: Target
    let library: PaperLibraryStore

    func feedback(for node: PaperLibraryDragNode, at point: CGPoint, height: CGFloat) -> PaperLibraryDropFeedback? {
        guard case .item = node else { return nil }
        switch target {
        case .root: return .root
        case .folder(let id), .breadcrumbFolder(let id):
            return library.folders.contains(where: { $0.id == id }) ? .insideFolder(id) : nil
        case .item: return nil
        }
    }

    func move(_ node: PaperLibraryDragNode, to placement: PaperLibraryDropFeedback) -> Bool {
        guard case .item(let id) = node else { return false }
        return library.moveItem(id: id, to: parentID(for: placement))
    }

    func parentID(for placement: PaperLibraryDropFeedback) -> UUID? {
        switch placement {
        case .root: return nil
        case .insideFolder(let id): return id
        }
    }
}

struct PaperAncestorMenu {
    let folders: [PaperLibraryFolder]
    let open: (UUID?) -> Void
}

/// A native source owns the initial mouse gesture, so the hosted SwiftUI
/// button cannot consume the drag in its click-tracking loop.
struct PaperLibraryDragRow<Content: View>: NSViewRepresentable {
    let library: PaperLibraryStore
    let target: PaperLibraryDropDestination.Target
    var node: PaperLibraryDragNode? = nil
    var toolTip: String? = nil
    var ancestorMenu: PaperAncestorMenu? = nil
    var isEnabled: Bool
    var onClick: ((CGPoint) -> Void)? = nil
    var onDragState: (Bool) -> Void
    var onFeedback: (PaperLibraryDropFeedback?) -> Void
    var onMove: (UUID?) -> Void
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> PaperLibraryDragView {
        let view = PaperLibraryDragView(frame: .zero)
        let host = NSHostingView(rootView: content())
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        view.hostedView = host
        return view
    }

    func updateNSView(_ view: PaperLibraryDragView, context: Context) {
        (view.hostedView as? NSHostingView<Content>)?.rootView = content()
        view.destination = PaperLibraryDropDestination(target: target, library: library)
        view.node = node
        view.ancestorMenu = ancestorMenu
        if view.toolTip != toolTip { view.toolTip = toolTip }
        view.onClick = onClick
        view.onDragState = onDragState
        view.onFeedback = onFeedback
        view.onMove = onMove
        view.isEnabled = isEnabled
    }

    static func dismantleNSView(_ view: PaperLibraryDragView, coordinator: ()) { view.disconnect() }
}

class PaperLibraryDragView: NSView, NSDraggingSource {
    var hostedView: NSView?
    var destination: PaperLibraryDropDestination?
    var node: PaperLibraryDragNode?
    var ancestorMenu: PaperAncestorMenu?
    var isEnabled = true {
        didSet {
            if isEnabled { registerForDraggedTypes([PaperLibraryDragPayload.type]) }
            else { unregisterDraggedTypes(); finishDrag() }
        }
    }
    var onClick: ((CGPoint) -> Void)?
    var onDragState: ((Bool) -> Void)?
    var onFeedback: ((PaperLibraryDropFeedback?) -> Void)?
    var onMove: ((UUID?) -> Void)?
    private var mouseDownPoint: CGPoint?
    private(set) var isDragging = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        hostedView?.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // The back control handles both buttons here so a context click never navigates.
        if isEnabled && ancestorMenu != nil { return self }
        // Keep folder and paper menus on the original SwiftUI content.
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true { return hit }
        return isEnabled && node != nil ? self : hit
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isEnabled, let ancestorMenu else { return super.menu(for: event) }
        let menu = NSMenu(title: "返回上级")
        func add(_ title: String, id: UUID?) {
            let item = menu.addItem(withTitle: title, action: #selector(openAncestor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        add("纸张库", id: nil)
        for folder in ancestorMenu.folders { add(folder.name, id: folder.id) }
        return menu
    }

    @objc private func openAncestor(_ item: NSMenuItem) {
        guard isEnabled else { return }
        ancestorMenu?.open(item.representedObject as? UUID)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard ancestorMenu != nil else { super.rightMouseDown(with: event); return }
        mouseDownPoint = nil
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, node != nil || ancestorMenu != nil else { return }
        if ancestorMenu != nil && event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, !isDragging, let start = mouseDownPoint,
              let node else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        // A swipe over a folder should neither move the folder nor select it on release.
        mouseDownPoint = nil
        guard case .item = node, let destination, !destination.library.isBusy else { return }
        isDragging = true
        onDragState?(true)
        let payload = PaperLibraryDragPayload(node: node, directory: destination.library.directory)
        beginPaperDragging(with: event, item: payload.pasteboardItem())
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let shouldClick = isEnabled && mouseDownPoint != nil && !isDragging && bounds.contains(point)
        mouseDownPoint = nil
        if shouldClick { onClick?(point) }
    }

    func beginPaperDragging(with event: NSEvent, item: NSPasteboardItem) {
        guard window != nil, case .item(let id) = node else { finishDrag(); return }
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let name = destination?.library.items.first(where: { $0.id == id })?.displayName ?? "纸张"
        let size = CGSize(width: min(190, max(92, CGFloat(name.count) * 13 + 46)), height: 31)
        let image = NSImage(size: size, flipped: false) { rect in
            AppPalette.nsSurface.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            AppPalette.nsBorder.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
            let icon = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            icon?.draw(in: CGRect(x: 10, y: 7, width: 17, height: 17))
            (name as NSString).draw(in: CGRect(x: 34, y: 6, width: size.width - 42, height: 20),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 13),
                                                     .foregroundColor: NSColor.labelColor])
            return true
        }
        draggingItem.setDraggingFrame(CGRect(origin: .zero, size: size), contents: image)
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard context == .withinApplication, case .item = node else { return [] }
        return [.move, .copy]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishDrag()
    }

    func finishDrag() {
        mouseDownPoint = nil
        if isDragging { isDragging = false; onDragState?(false) }
        onFeedback?(nil)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let (_, placement) = proposal(for: sender) else { onFeedback?(nil); return [] }
        onFeedback?(placement)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onFeedback?(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onFeedback?(nil) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { proposal(for: sender) != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { onFeedback?(nil) }
        guard let destination, let (node, placement) = proposal(for: sender),
              destination.move(node, to: placement) else { return false }
        onMove?(destination.parentID(for: placement))
        return true
    }

    private func proposal(for sender: NSDraggingInfo) -> (PaperLibraryDragNode, PaperLibraryDropFeedback)? {
        guard isEnabled, let destination, !destination.library.isBusy,
              let node = PaperLibraryDragPayload.read(from: sender.draggingPasteboard, library: destination.library) else { return nil }
        let point = convert(sender.draggingLocation, from: nil)
        guard bounds.contains(point),
              let placement = destination.feedback(for: node, at: point, height: bounds.height) else { return nil }
        return (node, placement)
    }

    func disconnect() {
        isEnabled = false
        destination = nil
        ancestorMenu = nil
        onClick = nil
        onDragState = nil
        onFeedback = nil
        onMove = nil
    }
}
