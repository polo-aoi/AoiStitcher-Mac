import AppKit
import SwiftUI

@MainActor enum PaperLibraryDragInteractionTests {
    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "PaperLibraryDragInteractionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("paper-drag-tests-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: directory) }
        let library = PaperLibraryStore(directory: directory, trashOnDelete: false)
        let first = library.createFolder(named: "第一", parentID: nil)!
        let second = library.createFolder(named: "第二", parentID: nil)!
        let child = library.createFolder(named: "子级", parentID: first)!
        let paper = library.createColor(named: "子级底图", color: .red, parentID: child)!

        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = PaperDragTestContent(frame: CGRect(x: 0, y: 0, width: 400, height: 700))
        window.contentView = content
        defer { window.close() }
        var rowNumber = 0
        func row(_ target: PaperLibraryDropDestination.Target, node: PaperLibraryDragNode? = nil) -> RecordingPaperDragView {
            let view = RecordingPaperDragView(frame: CGRect(x: 20, y: 20 + rowNumber * 38, width: 300, height: 34))
            rowNumber += 1
            view.destination = PaperLibraryDropDestination(target: target, library: library)
            view.node = node
            view.isEnabled = true
            content.addSubview(view)
            return view
        }
        var pasteboards: [NSPasteboard] = []
        defer { pasteboards.forEach { $0.releaseGlobally() } }
        func pasteboard(_ node: PaperLibraryDragNode, directory otherDirectory: URL? = nil) -> NSPasteboard {
            let board = NSPasteboard(name: NSPasteboard.Name("paper-drag-\(UUID().uuidString)"))
            board.writeObjects([PaperLibraryDragPayload(node: node,
                directory: otherDirectory ?? library.directory).pasteboardItem()])
            pasteboards.append(board)
            return board
        }
        func drag(_ node: PaperLibraryDragNode, onto view: NSView, at point: CGPoint = CGPoint(x: 100, y: 17)) -> PaperTestDraggingInfo {
            PaperTestDraggingInfo(pasteboard: pasteboard(node), point: view.convert(point, to: nil))
        }

        let hostedWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 54),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        hostedWindow.isReleasedWhenClosed = false
        defer { hostedWindow.close() }
        let hosted = NSHostingView(rootView: VStack(spacing: 0) {
            PaperLibraryDragRow(library: library, target: .item(paper.id), node: .item(paper.id), isEnabled: true,
                                onClick: { _ in }, onDragState: { _ in }, onFeedback: { _ in }, onMove: { _ in }) {
                Button("底图行") {}.frame(maxWidth: .infinity, minHeight: 34)
            }.frame(height: 34)
            PaperLibraryDragRow(library: library, target: .root, isEnabled: true,
                                onDragState: { _ in }, onFeedback: { _ in }, onMove: { _ in }) {
                Button("底图根目录") {}.frame(maxWidth: .infinity, minHeight: 20)
            }.frame(height: 20)
        }.frame(width: 300, height: 54))
        hostedWindow.contentView = hosted
        settleLayout(hosted)
        func nativeRows(in view: NSView) -> [PaperLibraryDragView] {
            if let row = view as? PaperLibraryDragView { return [row] }
            return view.subviews.flatMap { nativeRows(in: $0) }
        }
        let mounted = nativeRows(in: hosted)
        try check(mounted.count == 2
                  && mounted.allSatisfy { $0.registeredDraggedTypes.contains(PaperLibraryDragPayload.type) },
                  "The actual SwiftUI sidebar rows install native sources and breadcrumb destinations")
        let rootHosted = mounted.first { $0.node == nil }!
        try check(rootHosted.draggingEntered(drag(.item(paper.id), onto: rootHosted,
                                               at: CGPoint(x: 120, y: 10))) == .move,
                  "The mounted root breadcrumb accepts an image from a nested directory")

        let source = row(.item(paper.id), node: .item(paper.id))
        let hostedButton = NSHostingView(rootView: Button("子级底图") {})
        source.hostedView = hostedButton
        source.addSubview(hostedButton)
        source.layoutSubtreeIfNeeded()
        var clicks = 0
        var states: [Bool] = []
        source.onClick = { _ in clicks += 1 }
        source.onDragState = { states.append($0) }
        source.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 30, y: 17), in: source))
        source.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 33, y: 17), in: source))
        source.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 33, y: 17), in: source))
        try check(clicks == 1 && source.startedItems.isEmpty,
                  "Small pointer movement still uses the image on click")
        source.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 30, y: 17), in: source))
        source.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 35, y: 17), in: source))
        try check(source.isDragging && source.startedItems.count == 1
                  && states == [true], "A deliberate drag starts a native move once")
        let sourceBoard = NSPasteboard(name: NSPasteboard.Name("paper-source-\(UUID().uuidString)"))
        pasteboards.append(sourceBoard)
        sourceBoard.writeObjects([source.startedItems[0]])
        try check(PaperLibraryDragPayload.read(from: sourceBoard, library: library) == .item(paper.id)
                  && sourceBoard.availableType(from: [.fileURL, .string]) == nil,
                  "The drag payload contains an internal ID without exposing raw file URLs")
        source.finishDrag()
        source.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 35, y: 17), in: source))
        try check(states == [true, false] && clicks == 1,
                  "Finishing a drag does not accidentally use the image")

        let target = row(.folder(second))
        var feedback: PaperLibraryDropFeedback?
        var movedParent: UUID?
        target.onFeedback = { feedback = $0 }
        target.onMove = { movedParent = $0 }
        for y in [2.0, 17.0, 32.0] {
            let proposal = drag(.item(paper.id), onto: target, at: CGPoint(x: 100, y: y))
            try check(target.draggingUpdated(proposal) == .move && feedback == .insideFolder(second),
                      "Every part of a folder row means move into that folder")
        }
        let intoSecond = drag(.item(paper.id), onto: target)
        try check(target.performDragOperation(intoSecond)
                  && library.items.first(where: { $0.id == paper.id })?.parentID == second
                  && movedParent == second
                  && manager.fileExists(atPath: directory.appendingPathComponent("第二/子级底图.png").path),
                  "Dropping into a folder moves the real file and reports the destination")
        let root = row(.root)
        try check(root.performDragOperation(drag(.item(paper.id), onto: root))
                  && library.items.first(where: { $0.id == paper.id })?.parentID == nil,
                  "Dropping on the root breadcrumb moves an image to the real root")
        let folderTab = row(.folder(child), node: .folder(child))
        var navigations = 0
        folderTab.onClick = { _ in navigations += 1 }
        folderTab.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 12, y: 15), in: folderTab))
        folderTab.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 40, y: 15), in: folderTab))
        folderTab.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 40, y: 15), in: folderTab))
        try check(folderTab.startedItems.isEmpty && !folderTab.isDragging && navigations == 0,
                  "Dragging a folder tab neither moves nor opens it")
        folderTab.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 12, y: 15), in: folderTab))
        folderTab.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 12, y: 15), in: folderTab))
        try check(navigations == 1, "A single click still navigates")
        let breadcrumb = row(.breadcrumbFolder(second))
        for destination in [root, target, breadcrumb] {
            let oldPayload = drag(.folder(child), onto: destination)
            try check(destination.draggingEntered(oldPayload).isEmpty &&
                      !destination.performDragOperation(oldPayload),
                      "Folder moves from older clients are rejected at every drop target")
        }
        try check(target.destination?.move(.folder(child), to: .insideFolder(second)) == false &&
                  manager.fileExists(atPath: directory.appendingPathComponent("第一/子级").path),
                  "The sidebar cannot change the folder hierarchy")
        try manager.moveItem(at: library.url(for: child),
                             to: library.url(for: second).appendingPathComponent("子级"))
        library.load()
        try check(library.folders.first(where: { $0.id == child })?.parentID == second,
                  "Finder moves are still reflected in the library")
        let itemTarget = row(.item(paper.id))
        try check(itemTarget.draggingEntered(drag(.folder(child), onto: itemTarget)).isEmpty,
                  "Image rows are not ambiguous sibling-sorting targets")
        let descendant = row(.folder(child))
        try check(descendant.draggingEntered(drag(.folder(second), onto: descendant)).isEmpty,
                  "A folder cannot be dropped into its descendant")
        let foreign = PaperTestDraggingInfo(pasteboard: pasteboard(.item(paper.id),
            directory: directory.appendingPathComponent("other")), point: target.convert(CGPoint(x: 100, y: 17), to: nil))
        try check(target.draggingEntered(foreign).isEmpty,
                  "Payloads from another library are rejected")
        let unknown = drag(.item(UUID()), onto: target)
        try check(target.draggingEntered(unknown).isEmpty,
                  "Unknown or removed image IDs are rejected")
        target.isEnabled = false
        try check(target.draggingEntered(drag(.item(paper.id), onto: target)).isEmpty,
                  "Disabled targets cannot receive moves")
        target.isEnabled = true

        let staleID = library.createFolder(named: "待删除", parentID: nil)!
        let stale = row(.folder(staleID))
        let hovering = drag(.item(paper.id), onto: stale)
        try check(stale.draggingEntered(hovering) == .move,
                  "An existing folder accepts the initial hover")
        library.removeFolder(id: staleID)
        try check(!stale.performDragOperation(hovering)
                  && library.items.first(where: { $0.id == paper.id })?.parentID == nil,
                  "The final drop validates that its target still exists")
        source.disconnect()
        target.disconnect()
        try check(source.destination == nil && target.destination == nil,
                  "Dismantling rows disconnects their native drag state")
        return checks
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in view: NSView) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private static func settleLayout(_ view: NSView) {
        for _ in 0..<4 {
            view.layoutSubtreeIfNeeded()
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }
}

@MainActor private final class RecordingPaperDragView: PaperLibraryDragView {
    var startedItems: [NSPasteboardItem] = []
    override func beginPaperDragging(with event: NSEvent, item: NSPasteboardItem) { startedItems.append(item) }
}

@MainActor private final class PaperDragTestContent: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class PaperTestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    var draggingSource: Any? { nil }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(pasteboard: NSPasteboard, point: CGPoint) { draggingPasteboard = pasteboard; draggingLocation = point }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
