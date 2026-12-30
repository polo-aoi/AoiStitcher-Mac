import AppKit
import SwiftUI

@MainActor enum EditorMaterialRegressionTests {
    static func run() async throws -> Int {
        _ = NSApplication.shared
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ reason: String) throws {
            if !value() {
                throw NSError(domain: "EditorMaterialRegression", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: reason])
            }
            checks += 1
        }
        func settle(_ pending: () -> Bool) async throws {
            for _ in 0..<300 where pending() { try await Task.sleep(for: .milliseconds(10)) }
            try check(!pending(), "Material import did not finish")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ProjectLibraryStore(temporarySession: true)
        func png(width: Int, height: Int, color: NSColor) -> Data {
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)!
            for x in 0..<width {
                for y in 0..<height { image.setColor(color, atX: x, y: y) }
            }
            return image.representation(using: .png, properties: [:])!
        }
        let portrait = png(width: 20, height: 30, color: NSColor(deviceRed: 0.2, green: 0.6, blue: 0.6, alpha: 1))
        let landscape = png(width: 30, height: 20, color: NSColor(deviceRed: 0.8, green: 0.5, blue: 0.2, alpha: 1))
        let originals = try (0..<61).map { index in
            let url = folder.appendingPathComponent(String(format: "photo-%02d.png", index))
            try (index == 30 ? landscape : portrait).write(to: url)
            return url
        }
        let initialCount = 37
        library.importURLs(Array(originals.prefix(initialCount)))
        try await settle { library.isImporting }
        let ids = library.currentProject!.orderedActiveAssets.map(\.id)
        try check(ids.count == initialCount, "Temporary project receives the test photos")
        let projectID = library.currentProject!.id
        for id in ids.prefix(13) { _ = library.createGroup([id]) }
        let dense = Array(ids[13..<29])
        let mixed = Array(ids[29..<32])
        library.createGroup(Set(dense))
        library.createGroup(Set(mixed))
        let order = [ids[34], ids[32], ids[33]]
        let groupID = library.createGroup(Set(order))!
        library.setGroupAssetOrder(order, in: groupID)
        let groups = library.currentProject!.groups
        let loose = Array(ids.suffix(2))
        let expected = order.map { id in library.assetURL(library.currentProject!.assets.first { $0.id == id }!) }
        let nav = ProjectMaterialNavigation()
        nav.selection = .init(ids: Set(order), groupID: groupID, wholeGroup: true)
        var selection = EditorMaterialSelection()
        let target = selection.reveal(nav.selection, groups: groups, loose: loose)
        try check(target == groupID && selection.wholeGroup, "Reveal the selected group")
        try check(selection.dragging(order[0], order: order) == [order[0]],
                  "A thumbnail remains independently draggable after revealing an entire group")
        let memberTarget = selection.reveal(.init(ids: [order[1]], groupID: groupID), groups: groups, loose: loose)
        try check(memberTarget == groupID && selection.ids == [order[1]] && !selection.wholeGroup,
                  "A single member reveals its row without selecting the entire group")
        selection.choose(order[2], in: groupID, order: order, modifiers: [])
        selection.choose(order[0], in: groupID, order: order, modifiers: [.command])
        try check(selection.dragging(order[2], order: order) == [order[0], order[2]],
                  "Command-selected thumbnails use group order, not click order")
        selection.choose(order[2], in: groupID, order: order, modifiers: [.shift])
        try check(selection.dragging(order[1], order: order) == order, "Shift-click selects the range")
        selection.choose(ids[0], in: groups[0].id, order: [ids[0]], modifiers: [.command])
        try check(selection.ids == [ids[0]], "A new group clears the previous group's selection")
        let looseTarget = selection.reveal(.init(ids: Set(loose)), groups: groups, loose: loose)
        try check(looseTarget == loose.first && selection.filter == .loose && selection.ids == Set(loose),
                  "A library selection can switch the sidebar back to loose photos")
        let batch = EditorMaterialBatch(projectID: projectID, workspace: "gridCollage", assetIDs: order)
        try check(batch.urls(in: library, for: .gridCollage) == expected, "Resolve original paths in group order")
        try check(batch.urls(in: library, for: .longStitch) == nil &&
                  batch.urls(in: ProjectLibraryStore(temporarySession: true), for: .gridCollage) == nil,
                  "A batch cannot enter another tool or another session")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1004, height: 680),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let domain = "AoiStitcher.material-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: "editor.materialExpanded")
        let grid = GridCollageStore()
        let fixture = EditorMaterialSplit(library: library, workspace: "gridCollage", isBusy: false) {
            Color.clear.overlay {
                EditorMaterialDestination(operation: .gridCollage, isActive: true, library: library) { urls in
                    grid.importURLs(urls, projectMode: .append, matchEmptyGrid: true)
                }
            }
        }.environmentObject(nav).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: fixture)
        window.contentView = host
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
        }
        for _ in 0..<14 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        func activeHandles() -> [EditorMaterialDragSource] {
            views(EditorMaterialDragSource.self, in: host).filter { !$0.visibleRect.isEmpty && $0.makeBatch?() != nil }
        }
        let handles = activeHandles()
        guard let header = handles.first(where: { $0.makeBatch?() == batch }),
              let destination = views(EditorMaterialDropView.self, in: host).first else {
            throw NSError(domain: "EditorMaterialRegression", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Offscreen group not revealed or drop area missing. Visible handles \(handles.count)"])
        }
        try check(header.bounds.width > 120 && destination.bounds.width >= 760,
                  "The group handle and canvas remain usable at the minimum width")
        try check(handles.contains(where: { $0.makeBatch?()?.assetIDs == [order[0]] }),
                  "Dragging a thumbnail uses only its own photo")
        let visiblePhotos = handles.filter { handle in order.contains { handle.makeBatch?()?.assetIDs == [$0] } }
        try check(visiblePhotos.count == 3 && visiblePhotos.allSatisfy { $0.bounds.width > 40 },
                  "Photo drag surfaces cover the visible thumbnails")
        func checkRow(_ members: [UUID]) throws -> CGFloat {
            let sources = activeHandles()
            let photos = members.compactMap { id in sources.first { $0.makeBatch?()?.assetIDs == [id] } }
            let frames = photos.map { $0.convert($0.bounds, to: host) }
            guard let bar = sources.first(where: { $0.makeBatch?()?.assetIDs == members }),
                  let first = frames.first, frames.count == members.count else {
                throw NSError(domain: "EditorMaterialRegression", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Missing thumbnails in a group of \(members.count)"])
            }
            let row = bar.convert(bar.bounds, to: host)
            try check(abs(first.minX - row.minX) < 1, "The first photo starts at the left edge of its group")
            try check(frames.allSatisfy { abs($0.minY - first.minY) < 1 && abs($0.height - first.height) < 1 &&
                                           $0.minX >= row.minX - 1 && $0.maxX <= row.maxX + 1 },
                      "Every member fits on one equal-height row within the group")
            try check(zip(frames, frames.dropFirst()).allSatisfy { (0.5...5).contains($1.minX - $0.maxX) },
                      "Adjacent images have small gaps in group order")
            try check(photos.allSatisfy { photo in
                guard let image = photo.thumbnail else { return false }
                return abs(photo.bounds.width - photo.bounds.height * image.size.width / image.size.height) <= 1.5
            }, "Each drag surface matches the photo aspect ratio without blank side panels")
            return first.height
        }
        let portraitHeight = try checkRow(order)
        try check(abs(portraitHeight - 92) < 1, "A row with enough space respects the thumbnail slider")
        _ = try checkRow(mixed)
        _ = try checkRow(dense)
        if let location = ProcessInfo.processInfo.environment["AOI_MATERIAL_PREVIEW"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: location))
        }
        func checkHit(_ view: NSView) throws {
            // hitTest takes coordinates in the container's superview.
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: host.superview)
            let hit = host.hitTest(point)
            try check(hit === view, "Expected \(view) at \(point), received \(String(describing: hit))")
        }
        try checkHit(header)
        try checkHit(visiblePhotos.first { $0.makeBatch?()?.assetIDs == [order[0]] }!)
        try check(visiblePhotos.contains { $0.thumbnail != nil }, "Visible material rows load thumbnail previews")
        try check(destination.registeredDraggedTypes.isEmpty && grid.photoCount == 0,
                  "Revealing a group does not import photos or intercept Finder drops")

        window.setContentSize(CGSize(width: 962, height: 680))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let narrowHeight = try checkRow(order)
        try check(narrowHeight < portraitHeight, "Narrowing the sidebar scales down the entire row")
        _ = try checkRow(mixed)
        _ = try checkRow(dense)

        // Switch from the end of a long list to a short one using the actual header button.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(100))
        func clickHeader(at x: CGFloat, y: CGFloat = 22) async throws {
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(50))
            }
            host.layoutSubtreeIfNeeded()
        }
        func clickFilter() async throws -> [EditorMaterialDragSource] {
            try await clickHeader(at: 140)
            return activeHandles()
        }
        let lastGroupY = header.convert(header.bounds, to: host).minY
        let looseHandles = try await clickFilter()
        try check(looseHandles.count == loose.count && loose.allSatisfy { id in
            looseHandles.contains { $0.makeBatch?()?.assetIDs == [id] }
        }, "One click shows the ungrouped photos without retaining the previous scroll offset")
        try checkHit(looseHandles[0])
        let groupedHandles = try await clickFilter()
        try check(groupedHandles.contains { $0.makeBatch?() == batch &&
            abs($0.convert($0.bounds, to: host).minY - lastGroupY) < 1 },
                  "Returning from a short list preserves the last group's position")

        // Make both lists scrollable, then leave a partially visible photo at each top edge.
        library.importURLs(Array(originals.dropFirst(initialCount)))
        try await settle { library.isImporting }
        try await Task.sleep(for: .milliseconds(120))
        func scroll(to y: CGFloat) async throws {
            guard let list = activeHandles().first?.enclosingScrollView else {
                throw NSError(domain: "EditorMaterialRegression", code: 5)
            }
            list.contentView.scroll(to: CGPoint(x: 0, y: y))
            list.reflectScrolledClipView(list.contentView)
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
        }
        func topPhoto() throws -> (id: UUID, y: CGFloat) {
            let photos = activeHandles().filter { $0.bounds.height > 30 && $0.visibleRect.intersects($0.bounds) }
            guard let first = photos.min(by: { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }),
                  let id = first.makeBatch?()?.assetIDs.first else {
                throw NSError(domain: "EditorMaterialRegression", code: 6)
            }
            return (id, first.convert(first.bounds, to: host).minY)
        }
        try await scroll(to: 543)
        let groupPosition = try topPhoto()
        _ = try await clickFilter()
        try await scroll(to: 1010)
        let loosePosition = try topPhoto()
        try check(groupPosition.id != loosePosition.id && !loose.contains(loosePosition.id),
                  "Both lists have scrolled to different photos")
        for _ in 0..<2 {
            for expected in [groupPosition, loosePosition] {
                _ = try await clickFilter()
                let restored = try topPhoto()
                try check(restored.id == expected.id && abs(restored.y - expected.y) < 1,
                          "Each filter preserves its top photo and partial scroll offset")
            }
        }
        _ = try await clickFilter()
        try await scroll(to: 0)
        let firstGroup = activeHandles().filter { $0.makeBatch?()?.assetIDs == [ids[0]] }
        try check(firstGroup.count == 2 && firstGroup.allSatisfy { abs($0.convert($0.bounds, to: host).minX - 15) < 1 },
                  "Scrolling back to the top shows the first group with its single photo aligned to the left")

        try await clickHeader(at: 130, y: 58)
        let adjustedSize = defaults.double(forKey: "editor.materialThumbnail")
        try check(adjustedSize > 92 && firstGroup.contains { abs($0.bounds.height - adjustedSize) < 1 },
                  "The slider directly under the header resizes the visible photo")

        // A stationary pointer must reach the same button at either sidebar width.
        for width: CGFloat in [962, 1200] {
            window.setContentSize(CGSize(width: width, height: 680))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let canvasWidth = destination.bounds.width
            try await clickHeader(at: 19)
            try check(!defaults.bool(forKey: "editor.materialExpanded") && destination.bounds.width > canvasWidth,
                      "The top-left button collapses the sidebar and frees canvas space")
            try await clickHeader(at: 19)
            try check(defaults.bool(forKey: "editor.materialExpanded") && destination.bounds.width == canvasWidth,
                      "Clicking the same spot restores the previous sidebar width")
            try check(defaults.double(forKey: "editor.materialThumbnail") == adjustedSize,
                      "Collapsing the sidebar preserves the thumbnail setting")
        }

        // Replace only the interactive AppKit drag session. The source and three
        // destination callbacks below process real mouse events and pasteboards.
        let source = RecordingMaterialHandle(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
        host.addSubview(source)
        defer { source.finishMaterialDragging() }
        func drag(_ batch: EditorMaterialBatch) throws -> TransferDraggingInfo {
            source.makeBatch = { batch }
            source.item = nil
            func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: source.convert(CGPoint(x: x, y: 15), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            source.mouseDown(with: event(.leftMouseDown, x: 8))
            source.mouseDragged(with: event(.leftMouseDragged, x: 10))
            try check(source.item == nil, "Small pointer motion cannot import a group")
            source.mouseDragged(with: event(.leftMouseDragged, x: 18))
            let board = NSPasteboard.withUniqueName()
            guard let item = source.item?.item as? NSPasteboardItem, board.writeObjects([item]) else {
                throw NSError(domain: "EditorMaterialRegression", code: 3)
            }
            return TransferDraggingInfo(pasteboard: board, source: source)
        }
        let pair = EditorMaterialBatch(projectID: projectID, workspace: "gridCollage", assetIDs: Array(order.prefix(2)))
        let info = try drag(pair)
        defer { info.draggingPasteboard.releaseGlobally() }
        try check(destination.draggingEntered(info) == .copy && destination.performDragOperation(info),
                  "The mounted grid takes one ordered batch")
        source.finishMaterialDragging()
        try await settle { grid.isLoading }
        try check(grid.slotCount == 2 && grid.orderedSlots.compactMap(\.imageURL) == Array(expected.prefix(2)),
                  "The empty three-slot grid shrinks to the two dropped photos")
        grid.importURLs(expected, projectMode: .append, matchEmptyGrid: true)
        try await settle { grid.isLoading }
        let before = grid.orderedSlots.compactMap(\.imageURL)
        try check(before == Array(expected.prefix(2)) + expected, "Another group appends without replacing a photo")
        grid.importURLs(Array(repeating: expected[0], count: 12), projectMode: .append, matchEmptyGrid: true)
        try check(!grid.isLoading && grid.orderedSlots.compactMap(\.imageURL) == before,
                  "Over-capacity batch leaves all prior grid slots intact")
        grid.importURLs([expected[1], folder.appendingPathComponent("missing.png")],
                        projectMode: .append, matchEmptyGrid: true)
        try await settle { grid.isLoading }
        try check(grid.orderedSlots.compactMap(\.imageURL) == before, "An unreadable group leaves the grid intact")
        let longBatch = EditorMaterialBatch(projectID: projectID, workspace: "longStitch", assetIDs: order)
        let stitch = try drag(longBatch)
        defer { stitch.draggingPasteboard.releaseGlobally() }
        try check(destination.registeredDraggedTypes.isEmpty && !destination.performDragOperation(stitch),
                  "The hidden grid cannot consume another tool's material drag")
        let bridge = ProjectEditorBridge()
        destination.operation = .longStitch
        destination.onDrop = { _ = bridge.send(operation: .longStitch, urls: $0) }
        try check(destination.draggingEntered(stitch) == .copy && destination.performDragOperation(stitch)
                  && bridge.request?.urls == expected && LongStitchImageBatch(expected).items().map(\.url) == expected,
                  "Long stitch receives the same original sequence")
        source.finishMaterialDragging()
        let canvas = CanvasWorkspaceView(frame: CGRect(x: 240, y: 0, width: 500, height: 600))
        let store = CanvasStore()
        canvas.store = store
        canvas.materialLibrary = library
        host.addSubview(canvas)
        canvas.synchronizeDocument()
        let layers = try drag(.init(projectID: projectID, workspace: "freeCanvas", assetIDs: order))
        defer { layers.draggingPasteboard.releaseGlobally() }
        layers.draggingLocation = canvas.convert(CGPoint(x: 250, y: 300), to: nil)
        try check(canvas.draggingEntered(layers) == .copy && canvas.performDragOperation(layers),
                  "Free canvas accepts the same group as a copy")
        source.finishMaterialDragging()
        try await settle { store.isLoading }
        try check(store.document.layers.compactMap { $0.photo?.url } == expected && store.photoCount == 3,
                  "Each original becomes its own photo layer")
        try check(library.currentProject?.groups == groups && library.currentProject?.activeAssets.count == originals.count,
                  "All three drops preserve every project photo and original group")
        library.removeAssets([order[0]])
        try check(batch.urls(in: library, for: .gridCollage) == nil, "Missing members invalidate a stale drag")
        return checks
    }
}

private final class RecordingMaterialHandle: EditorMaterialDragSource {
    var item: NSDraggingItem?
    override func beginMaterialDragging(_ item: NSDraggingItem, event: NSEvent) { self.item = item }
}
