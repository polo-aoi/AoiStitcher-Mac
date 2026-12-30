import AppKit
import SwiftUI

/// Native destination routing and SwiftUI attachment in hidden or transparent windows.
/// These checks never import files into or modify the user's project library.
@MainActor enum ProjectGroupBlankDropTests {
    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "ProjectGroupBlankDropTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 500))
        window.contentView = root
        let scroll = NSScrollView(frame: CGRect(x: 20, y: 20, width: 520, height: 440))
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        let document = FlippedBlankDropView(frame: CGRect(x: 0, y: 0, width: 500, height: 250))
        scroll.documentView = document
        root.addSubview(scroll)
        let row = ProjectPhotoGroupContainerView(scrollView: NSScrollView(frame: .zero))
        row.frame = CGRect(x: 4, y: 20, width: 480, height: 80)
        let board = ProjectMaterialDocumentView(frame: CGRect(x: 0, y: 0, width: 440, height: 80))
        row.scrollView.documentView = board
        document.addSubview(row)
        row.layoutSubtreeIfNeeded()
        let second = ProjectPhotoGroupContainerView(scrollView: NSScrollView(frame: .zero))
        second.frame = CGRect(x: 4, y: 120, width: 480, height: 80)
        document.addSubview(second)
        second.layoutSubtreeIfNeeded()
        scroll.tile()
        scroll.contentView.scroll(to: .zero)
        root.layoutSubtreeIfNeeded()
        let source = ProjectMaterialDocumentView(frame: .zero)
        let firstID = UUID(), secondID = UUID(), staleID = UUID()
        let valid: Set<UUID> = [firstID, secondID]
        let destination = ProjectGroupBlankDropView(frame: .zero)
        destination.validAssetIDs = valid
        var created: [Set<UUID>] = []
        var highlights: [Bool] = []
        destination.onCreateGroup = { created.append($0); return true }
        destination.onTargetChange = { highlights.append($0) }
        destination.attach(to: scroll)
        defer {
            ProjectMaterialDragState.shared.assetIDs = []
            destination.detach()
            window.close()
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let drag = BlankPhotoDraggingInfo(pasteboard: pasteboard, source: source)
        func payload(_ ids: [UUID]) throws {
            pasteboard.clearContents()
            pasteboard.setData(try JSONEncoder().encode(ids.map(\.uuidString)),
                               forType: ProjectMaterialBoard.assetPasteboardType)
            ProjectMaterialDragState.shared.assetIDs = ids
        }
        func point(_ view: NSView, _ point: CGPoint) {
            drag.draggingLocation = view.convert(point, to: nil)
        }
        func rootHit(_ view: NSView, _ point: CGPoint) -> NSView? {
            root.hitTest(root.superview?.convert(view.convert(point, to: nil), from: nil)
                         ?? view.convert(point, to: nil))
        }
        func nativeDestination(_ hit: NSView?) -> NSView? {
            var view = hit
            while let current = view {
                if current.registeredDraggedTypes.contains(ProjectMaterialBoard.assetPasteboardType) { return current }
                view = current.superview
            }
            return nil
        }
        try check(destination.superview === scroll.contentView && destination.frame == scroll.contentView.bounds,
                  "The scoped overlay covers exactly the viewport, including unused space below content")
        try check(rootHit(document, CGPoint(x: 200, y: 110)) !== destination,
                  "Normal mouse hits pass through the overlay")
        try check(destination.registeredDraggedTypes.isEmpty,
                  "An idle overlay has no AppKit drag region, independently of normal hit testing")
        try payload([firstID, secondID])
        try check(destination.registeredDraggedTypes == [ProjectMaterialBoard.assetPasteboardType],
                  "The incoming Published multi-photo drag immediately registers the blank destination")
        for p in [CGPoint(x: 200, y: 8), CGPoint(x: 200, y: 110), CGPoint(x: 200, y: 350)] {
            point(document, p)
            try check(rootHit(document, p) === destination,
                      "Padding, inter-row gaps and blank viewport below short content reach the new destination")
            try check(destination.draggingEntered(drag) == .move && destination.isDropTarget,
                      "Multiple current photos highlight blank space as a new group destination")
            try check(destination.prepareForDragOperation(drag) && destination.performDragOperation(drag),
                      "A blank drop commits a group using the final pointer position")
        }
        try check(created.count == 3 && created.allSatisfy { $0 == valid } && highlights.last == false,
                  "Each accepted drop delivers exactly the selected IDs and clears feedback")
        for (view, p) in [(row.handleView as NSView, CGPoint(x: 12, y: 40)),
                          (board as NSView, CGPoint(x: 30, y: 40)),
                          (second as NSView, CGPoint(x: 400, y: 40))] {
            point(view, p)
            try check(rootHit(view, p) !== destination && nativeDestination(rootHit(view, p)) !== destination,
                      "Existing group photos, handles and trailing blank space keep native destination routing")
            try check(destination.draggingUpdated(drag).isEmpty && !destination.performDragOperation(drag),
                      "The blank destination never creates a group inside an existing row")
        }
        point(document, CGPoint(x: 200, y: 350))
        row.onDropAssets = { created.append($0) }
        point(row.handleView, CGPoint(x: 12, y: 40))
        try check(nativeDestination(rootHit(row.handleView, CGPoint(x: 12, y: 40))) === row &&
                  row.performDragOperation(drag) && created.last == valid,
                  "An active blank overlay leaves existing row add-photos behavior callable through its native target")
        point(document, CGPoint(x: 200, y: 350))
        _ = destination.draggingEntered(drag)
        ProjectMaterialDragState.shared.assetIDs = []
        try check(!destination.isDropTarget && rootHit(document, CGPoint(x: 200, y: 350)) !== destination &&
                  destination.registeredDraggedTypes.isEmpty && !destination.performDragOperation(drag),
                  "Cancelling the source immediately unregisters its drag region and clears feedback")
        try payload([firstID])
        try check(destination.registeredDraggedTypes.contains(ProjectMaterialBoard.assetPasteboardType) &&
                  destination.draggingEntered(drag) == .move && destination.prepareForDragOperation(drag) &&
                  destination.performDragOperation(drag) && created.last == [firstID],
                  "A single photo registers the blank destination and creates a one-photo group")
        try payload([firstID, secondID, staleID])
        try check(destination.draggingEntered(drag).isEmpty && !destination.performDragOperation(drag),
                  "Payloads containing stale or foreign IDs do not silently create partial groups")
        try payload([firstID, secondID])
        destination.validAssetIDs = [firstID]
        try check(destination.draggingEntered(drag).isEmpty && !destination.performDragOperation(drag),
                  "Changes to the active project are revalidated at drop time")
        destination.validAssetIDs = valid
        drag.source = NSObject()
        try check(destination.draggingEntered(drag).isEmpty && !destination.performDragOperation(drag),
                  "External sources cannot forge an internal photo drag")
        drag.source = source
        pasteboard.setString(UUID().uuidString, forType: ProjectPhotoGroupDragPayload.type)
        try check(!destination.prepareForDragOperation(drag) && !destination.performDragOperation(drag),
                  "Whole-group drag payloads cannot accidentally create new groups")
        try payload([firstID, secondID])
        pasteboard.setData(Data("bad-json".utf8), forType: ProjectMaterialBoard.assetPasteboardType)
        try check(destination.draggingEntered(drag).isEmpty && !destination.performDragOperation(drag),
                  "Malformed payloads are rejected")
        try payload([firstID, secondID])
        pasteboard.setData(try JSONEncoder().encode([firstID.uuidString, "invalid-uuid"]),
                           forType: ProjectMaterialBoard.assetPasteboardType)
        try check(!destination.performDragOperation(drag), "Malformed UUID members invalidate the whole payload")
        try payload([firstID, secondID])
        _ = destination.draggingEntered(drag)
        destination.isActive = false
        try check(!destination.isDropTarget && rootHit(document, CGPoint(x: 200, y: 350)) !== destination &&
                  !destination.prepareForDragOperation(drag) && !destination.performDragOperation(drag),
                  "Inactive or modal workspaces release hits and reject drops")
        destination.isActive = true
        destination.onCreateGroup = { _ in false }
        try check(!destination.performDragOperation(drag), "A failed model commit reports failure to AppKit")
        destination.onCreateGroup = { created.append($0); return true }
        document.frame.size.height = 800
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 300))
        try check(destination.frame == scroll.contentView.bounds,
                  "Scrolling keeps the destination over the visible clip, rather than the original content origin")
        point(scroll.contentView, CGPoint(x: 200, y: 600))
        try check(destination.draggingEntered(drag) == .move, "Blank content remains droppable after scrolling")
        scroll.frame.size = CGSize(width: 440, height: 330)
        scroll.tile()
        try check(destination.frame == scroll.contentView.bounds,
                  "Resizing the pane follows the actual clip dimensions and excludes scrollbars")
        destination.attach(to: scroll)
        try check(scroll.contentView.subviews.filter { $0 === destination }.count == 1,
                  "Repeated attachment never duplicates the overlay")
        _ = destination.draggingEntered(drag)
        destination.detach()
        try check(destination.superview == nil && destination.scrollView == nil && !destination.isDropTarget &&
                  !destination.performDragOperation(drag), "Detaching clears feedback and rejects stale drops")

        // The empty SwiftUI pane must attach to the outer viewport and allow
        // drops even when its lazy content is much shorter than that viewport.
        let host = NSHostingView(rootView: BlankDropFixture(isActive: true, validIDs: valid))
        host.frame = root.bounds
        window.contentView = host
        func settle() async throws {
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await settle()
        guard let reader = descendants(of: host, matching: ProjectGroupBlankDropReaderView.self).first,
              let enclosing = reader.enclosingScrollView else {
            throw NSError(domain: "ProjectGroupBlankDropTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "SwiftUI blank drop reader did not attach"])
        }
        let installed = reader.destination
        try check(installed.superview === enclosing.contentView && installed.frame == enclosing.contentView.bounds &&
                  reader.hitTest(.zero) == nil, "The SwiftUI reader installs a scoped destination over the whole empty viewport")
        let blank = CGPoint(x: enclosing.contentView.bounds.midX, y: enclosing.contentView.bounds.maxY - 30)
        point(enclosing.contentView, blank)
        let hostPoint = host.superview?.convert(drag.draggingLocation, from: nil) ?? drag.draggingLocation
        try check(host.hitTest(hostPoint) === installed && installed.performDragOperation(drag),
                  "The real SwiftUI empty pane routes and accepts a drop below its short content")
        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blank-drop-layout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let fixtureLibrary = ProjectLibraryStore(projectsDirectory: fixtureDirectory)
        let fixtureGroup = UUID()
        let fixtureMembers = [firstID, secondID].map {
            ProjectAsset(id: $0, fileName: "photo.png", name: "photo.png", position: .zero, groupID: fixtureGroup)
        }
        host.rootView = BlankDropFixture(isActive: true, validIDs: valid, library: fixtureLibrary,
                                         groupID: fixtureGroup, members: fixtureMembers)
        try await settle()
        guard let hostedRow = descendants(of: host, matching: ProjectPhotoGroupContainerView.self).first,
              let hostedBoard = hostedRow.scrollView.documentView as? ProjectMaterialDocumentView else {
            throw NSError(domain: "ProjectGroupBlankDropTests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "SwiftUI group row did not attach"])
        }
        let previousCreated = created.count
        installed.onCreateGroup = { created.append($0); return true }
        for (view, p) in [(hostedRow.handleView as NSView, CGPoint(x: 12, y: 35)),
                          (hostedBoard as NSView, CGPoint(x: 24, y: 35)),
                          (hostedRow as NSView, CGPoint(x: hostedRow.bounds.maxX - 20, y: 35))] {
            point(view, p)
            let rootPoint = host.superview?.convert(drag.draggingLocation, from: nil) ?? drag.draggingLocation
            let hit = host.hitTest(rootPoint)
            try check(hit !== installed && nativeDestination(hit) !== installed && nativeDestination(hit) != nil,
                      "A real SwiftUI group row retains native photo/handle/trailing-space routing during a photo drag")
            try check(!installed.draggingEntered(drag).isEmpty && installed.prepareForDragOperation(drag) &&
                      installed.performDragOperation(drag) && created.count == previousCreated,
                      "If AppKit targets the registered overlay over a row, it forwards to the existing row without creating a group")
        }
        host.rootView = BlankDropFixture(isActive: false, validIDs: valid)
        try await settle()
        try check(!installed.isActive && !installed.performDragOperation(drag), "SwiftUI active state reaches the installed destination")
        reader.disconnect()
        try await settle()
        try check(installed.superview == nil && installed.onCreateGroup == nil && installed.onTargetChange == nil,
                  "Dismantling removes the overlay, callbacks and pending attachment")
        // Exercise the actual workspace at the minimum sidebar width, with far
        // more groups than can fit, including native click/drop routing and undo.
        ProjectMaterialDragState.shared.assetIDs = []
        let domain = "AoiStitcher-group-header-\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        prefs.set(220.0, forKey: "projectLibrary.groupSidebarWidth")
        let selected = [firstID, secondID, UUID()]
        let all = (0..<14).map { _ in UUID() } + selected
        let photos = all.enumerated().map { index, id in
            ProjectAsset(id: id, fileName: "\(index).png", name: "\(index).png",
                         position: CGPoint(x: CGFloat(index * 100), y: 0))
        }
        let originalGroups = all.prefix(14).map { ProjectPhotoGroup(id: UUID(), assetIDs: [$0]) }
        let sample = ProjectDocument(id: UUID(), name: "多人合影", createdAt: Date(), modifiedAt: Date(),
                                     assets: photos, exports: [], thumbnailSize: 100, groups: originalGroups)
        let folder = fixtureDirectory.appendingPathComponent(sample.id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(sample).write(to: folder.appendingPathComponent("project.json"))
        fixtureLibrary.openProject(id: sample.id)
        try check(fixtureLibrary.currentProject?.groups == originalGroups, "A full fourteen-group project is loaded")
        let nav = ProjectMaterialNavigation()
        let workspace = ProjectLibraryView(library: fixtureLibrary, projectID: sample.id, isActive: true,
                                           isDispatchPresented: .constant(false), onSend: { _, _, _ in false })
            .environmentObject(ProjectEditorBridge())
            .environmentObject(nav)
            .defaultAppStorage(prefs)
        let pane = NSHostingView(rootView: workspace)
        window.setContentSize(NSSize(width: 920, height: 484))
        window.contentView = pane
        // SwiftUI buttons ignore clicks delivered to an unordered window.
        // Keep the test window transparent and outside the user's click path.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.makeKeyAndOrderFront(nil)
        window.appearance = NSAppearance(named: .aqua)
        func layout() async throws {
            for _ in 0..<6 {
                pane.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        try await layout()
        let destinations = descendants(of: pane, matching: ProjectGroupBlankDropView.self)
        let quickDestinations = destinations.filter(\.isQuickGroupTarget)
        guard quickDestinations.count == 1, let strip = quickDestinations.first,
              let receiver = destinations.first(where: { !$0.isQuickGroupTarget }),
              let list = receiver.scrollView,
              let doc = list.documentView,
              let grid = descendants(of: pane, matching: ProjectMaterialDocumentView.self).first(where: { !$0.isGroupRow })
        else { throw NSError(domain: "GroupHeader", code: 1,
                             userInfo: [NSLocalizedDescriptionKey: "Full workspace did not install its native drop targets"]) }
        // Cross real lazy rows and their spacing while the original handle goes offscreen.
        do {
            let clip = list.contentView
            guard let start = descendants(of: pane, matching: ProjectPhotoGroupHandleView.self)
                    .first(where: { $0.groupID == originalGroups[0].id }),
                  start.groupLibrary === fixtureLibrary,
                  let viewport = ProjectGroupReorderView(handle: start, library: fixtureLibrary)
            else { throw NSError(domain: "GroupReorder", code: 1) }
            defer { viewport.finish() }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.writeObjects([ProjectPhotoGroupDragPayload.item(for: originalGroups[0].id)])
            let move = BlankPhotoDraggingInfo(pasteboard: board, source: viewport)
            let gap = ProjectGroupReorderView.spacing
            let stride = ProjectMaterialLayout(thumbnailSize: CGFloat(sample.groupThumbnailSize)).groupRowHeight + gap
            move.draggingLocation = doc.convert(CGPoint(x: 80, y: 2 * stride + gap / 2), to: nil)
            try check(viewport.superview === clip && clip.hitTest(clip.superview!.convert(move.draggingLocation, from: nil)) === viewport,
                      "The entire group list including gaps routes to the stable group drag destination")
            try check(viewport.draggingEntered(move) == .move && viewport.insertionY != nil,
                      "The gap after row two accepts a group")
            move.draggingLocation = clip.convert(CGPoint(x: clip.bounds.midX, y: clip.bounds.maxY - 3), to: nil)
            for tick in 0..<60 {
                try check(viewport.draggingUpdated(move) == .move && viewport.insertionY != nil,
                          "Periodic edge scroll retains a valid marker on tick \(tick)")
                if tick % 15 == 14 { try await layout() }
            }
            try check(clip.bounds.minY > clip.bounds.height && viewport.frame == clip.bounds,
                      "Auto-scroll crosses a full screen with the drag destination still attached")
            let slot = 10
            let line = CGFloat(slot) * stride + gap / 2
            doc.scroll(CGPoint(x: 0, y: line - clip.bounds.height / 2))
            try await layout()
            move.draggingLocation = doc.convert(CGPoint(x: 80, y: line), to: nil)
            let marker = viewport.convert(move.draggingLocation, from: nil).y
            try check(viewport.draggingUpdated(move) == .move && abs((viewport.insertionY ?? -9) - marker) < 1,
                      "After scrolling the insertion marker matches the current gap")
            viewport.draggingExited(move)
            try check(viewport.insertionY == nil && viewport.prepareForDragOperation(move) &&
                      viewport.performDragOperation(move), "Release recomputes the target even after hover feedback was cleared")
            var expected = originalGroups
            let moved = expected.removeFirst()
            expected.insert(moved, at: slot - 1)
            try check(fixtureLibrary.currentProject?.groups == expected, "The first group lands after group ten")
            viewport.finish()
            fixtureLibrary.undoLastEdit()
            doc.scroll(.zero)
            try await layout()
            try check(viewport.superview == nil && fixtureLibrary.currentProject?.groups == originalGroups,
                      "Ending a group drag restores normal hit testing and moving is undoable")
        }
        let anchor = strip.convert(strip.bounds, to: nil)
        try check(strip.enclosingScrollView == nil && doc.bounds.height > list.contentView.bounds.height
                  && anchor.width == ProjectQuickGroupDropLayout.seamWidth && anchor.width >= 48
                  && abs(anchor.maxX - list.convert(list.bounds, to: nil).minX) < 0.5
                  && anchor.height == list.bounds.height,
                  "The one quick group destination spans the viewport on the material side of the split")
        list.contentView.scroll(to: CGPoint(x: 0, y: 480))
        list.reflectScrolledClipView(list.contentView)
        try await layout()
        try check(list.contentView.bounds.origin.y > 0 && strip.convert(strip.bounds, to: nil) == anchor,
                  "Scrolling down the full list keeps the strip stationary")
        func preview(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["AOISTITCHER_GROUP_PREVIEWS"] else { return }
            let output = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            pane.displayIfNeeded()
            let rect = list.convert(list.bounds, to: pane).union(strip.convert(strip.bounds, to: pane))
                .insetBy(dx: -90, dy: 0).intersection(pane.bounds)
            guard let bitmap = pane.bitmapImageRepForCachingDisplay(in: rect) else { return }
            pane.cacheDisplay(in: rect, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        }
        func clickHeaderButton() throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: list.convert(list.bounds, to: nil).maxX - 42, y: anchor.maxY + 20),
                                                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                    throw NSError(domain: "GroupHeader", code: 2)
                }
                window.sendEvent(event)
            }
        }
        func pressReturn(_ board: ProjectMaterialDocumentView, keypad: Bool = false, repeatKey: Bool = false) throws {
            let characters = keypad ? "\u{3}" : "\r"
            guard window.makeFirstResponder(board),
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                               modifierFlags: keypad ? [.numericPad] : [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: repeatKey,
                                               keyCode: keypad ? 76 : 36) else {
                throw NSError(domain: "GroupHeader", code: 4)
            }
            board.keyDown(with: event)
        }
        try clickHeaderButton()
        try await layout()
        try check(fixtureLibrary.currentProject?.groups == originalGroups, "An empty selection cannot create an empty group")
        grid.onSelectionChange?(Set(selected))
        try await layout()
        try preview("selected")
        try check(nav.selectionCount == 3, "The workspace sees the three picked photos")
        try check(strip.registeredDraggedTypes.isEmpty,
                  "The idle drag layer leaves the new group button clickable")
        try clickHeaderButton()
        try await layout()
        func hasExpectedGroup() -> Bool {
            guard let groups = fixtureLibrary.currentProject?.groups else { return false }
            return groups.count == 15 && groups.dropLast().elementsEqual(originalGroups) && groups.last?.assetIDs == selected
        }
        try preview("after")
        try check(hasExpectedGroup(), "Clicking the fixed button groups all three photos exactly once in material order")
        try check(list.contentView.bounds.maxY >= doc.bounds.maxY - 8, "The new group is revealed in the overflowing list")
        let newGroupID = fixtureLibrary.currentProject?.groups.last?.id
        try check(nav.selection.wholeGroup && nav.selection.groupID == newGroupID && nav.selection.ids == Set(selected),
                  "Creating a group publishes its location even though the number of selected photos did not change")
        try clickHeaderButton()
        try await layout()
        try check(hasExpectedGroup() && fixtureLibrary.currentProject?.groups.last?.id == newGroupID,
                  "Clicking again with the whole new group selected cannot create a duplicate")
        fixtureLibrary.undoLastEdit()
        try await layout()
        try check(fixtureLibrary.currentProject?.groups == originalGroups, "One undo restores the original fourteen groups")
        for keypad in [false, true] {
            list.contentView.scroll(to: CGPoint(x: 0, y: keypad ? 480 : 0))
            list.reflectScrolledClipView(list.contentView)
            grid.onFocus?()
            grid.onSelectionChange?(Set(selected))
            try await layout()
            try pressReturn(grid, keypad: keypad, repeatKey: true)
            try check(fixtureLibrary.currentProject?.groups == originalGroups, "Key repeat cannot silently regroup photos")
            try pressReturn(grid, keypad: keypad)
            try await layout()
            try check(hasExpectedGroup(), "Both Return keys create one new group in project order")
            try check(list.contentView.bounds.maxY >= doc.bounds.maxY - 8,
                      "Both Return keys reveal the newly inserted row from an earlier scroll position")
            fixtureLibrary.undoLastEdit()
            try await layout()
            try check(fixtureLibrary.currentProject?.groups == originalGroups, "The keyboard shortcut is a single undo step")
        }
        grid.onFocus?()
        grid.onSelectionChange?(Set(selected))
        try await layout()
        let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: grid.convert(CGPoint(x: 40, y: 40), to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let groupAction = grid.menu(for: rightClick)?.item(withTitle: "拼一组")
        try check(groupAction?.isEnabled == true && groupAction?.keyEquivalent == "\r"
                  && groupAction?.keyEquivalentModifierMask.isEmpty == true, "The menu and fixed button teach the same shortcut")
        list.contentView.scroll(to: .zero)
        list.reflectScrolledClipView(list.contentView)
        try await layout()
        try check(list.contentView.bounds.minY == 0, "Start the strip drop at the very top of the list")
        drag.source = grid
        let viewport = list.contentView.convert(list.contentView.bounds, to: pane)
        let offsetBeforeDrag = list.contentView.bounds.origin
        let idleStrip = strip.convert(strip.bounds, to: pane)
        func hitAtPointer() -> NSView? {
            pane.hitTest(pane.superview?.convert(drag.draggingLocation, from: nil) ?? drag.draggingLocation)
        }
        func visibleRows() -> [CGRect] {
            descendants(of: pane, matching: ProjectPhotoGroupContainerView.self)
                .map { $0.convert($0.bounds, to: pane) }
                .filter { viewport.intersects($0) }
                .sorted { $0.minY < $1.minY }
        }
        let initialRows = visibleRows()
        try payload(Array(selected.reversed()))
        try await layout()
        try preview("ready")
        let activeStrip = strip.convert(strip.bounds, to: pane)
        try check(activeStrip == idleStrip && abs(activeStrip.maxX - viewport.minX) < 0.5,
                  "The quick group destination covers the material edge and leaves group cards to the list")
        try check(list.contentView.convert(list.contentView.bounds, to: pane) == viewport
                  && list.contentView.bounds.origin == offsetBeforeDrag && initialRows.count >= 3
                  && visibleRows() == initialRows, "Starting a drag leaves all rows stationary")
        for x in [activeStrip.minX + 2, activeStrip.midX, activeStrip.maxX - 2] {
            for y in [activeStrip.minY + 2, activeStrip.maxY - 2] {
                point(pane, CGPoint(x: x, y: y))
                let localY = strip.convert(drag.draggingLocation, from: nil).y
                try check(nativeDestination(hitAtPointer()) === strip && strip.draggingEntered(drag) == .move
                          && strip.quickGroupTargetY == localY && strip.prepareForDragOperation(drag),
                          "The destination follows the pointer at both ends and across the full width")
                strip.draggingExited(drag)
                try check(strip.quickGroupTargetY == nil, "Leaving the destination clears the local marker")
            }
        }
        let markerHeight = ProjectQuickGroupDropLayout.markerHeight
        try check(ProjectQuickGroupDropLayout.markerCenter(at: 1, height: 180) == markerHeight / 2
                  && ProjectQuickGroupDropLayout.markerCenter(at: 60, height: 180) == 60
                  && ProjectQuickGroupDropLayout.markerCenter(at: 179, height: 180) == 180 - markerHeight / 2
                  && ProjectQuickGroupDropLayout.markerCenter(at: 3, height: 12) == 6,
                  "The local marker tracks the pointer and stays inside both ends of the viewport")
        for x in [activeStrip.minX - 3, activeStrip.maxX + 3] {
            point(pane, CGPoint(x: x, y: activeStrip.midY))
            try check(nativeDestination(hitAtPointer()) !== strip && !strip.prepareForDragOperation(drag),
                      "The quick drop leaves the surrounding material and group regions alone")
        }
        point(pane, CGPoint(x: activeStrip.midX, y: activeStrip.minY - 20))
        try check(!strip.performDragOperation(drag), "The title bar does not create groups when dragging")
        let firstRow = initialRows[0]
        for x in [firstRow.minX + 8, firstRow.midX] {
            point(pane, CGPoint(x: x, y: firstRow.midY))
            try check(nativeDestination(hitAtPointer()) !== strip && !strip.performDragOperation(drag),
                      "Both the handle edge and the photo area of an existing group keep their own destination")
        }
        point(pane, CGPoint(x: firstRow.midX, y: firstRow.maxY - 5))
        try check(receiver.draggingEntered(drag) == .move && receiver.prepareForDragOperation(drag)
                  && receiver.performDragOperation(drag), "The area just inside a row edge also accepts insertion")
        let inserted = fixtureLibrary.currentProject?.groups ?? []
        try check(inserted.count == 15 && inserted[1].assetIDs == selected &&
                  inserted[0] == originalGroups[0] && inserted[2] == originalGroups[1],
                  "Dropping into a gap inserts a new group in material order")
        ProjectMaterialDragState.shared.assetIDs = []
        fixtureLibrary.undoLastEdit()
        try await layout()
        try check(fixtureLibrary.currentProject?.groups == originalGroups, "Undo restores both neighboring groups")
        grid.onFocus?()
        grid.onSelectionChange?(Set(selected))
        try payload(Array(selected.reversed()))
        try await layout()
        point(strip, CGPoint(x: strip.bounds.midX, y: strip.bounds.height / 3))
        _ = strip.draggingEntered(drag)
        let previousY = strip.quickGroupTargetY
        point(strip, CGPoint(x: strip.bounds.midX, y: strip.bounds.height * 2 / 3))
        try check(strip.draggingUpdated(drag) == .move && previousY != nil
                  && strip.quickGroupTargetY != nil && strip.quickGroupTargetY != previousY,
                  "Moving within the destination updates the marker without leaving it")
        try await layout()
        try preview("drop")
        try check(strip.convert(strip.bounds, to: pane) == activeStrip && visibleRows() == initialRows,
                  "Hover feedback does not resize the target or shift a single row")
        point(strip, CGPoint(x: strip.bounds.midX, y: -8))
        try check(!strip.prepareForDragOperation(drag) && !strip.performDragOperation(drag) && !strip.isDropTarget,
                  "Releasing beyond the strip cannot accidentally create a group")
        point(strip, CGPoint(x: strip.bounds.midX, y: 16))
        _ = strip.draggingEntered(drag)
        ProjectMaterialDragState.shared.assetIDs = []
        try check(!strip.isDropTarget && !strip.performDragOperation(drag) && fixtureLibrary.currentProject?.groups == originalGroups,
                  "Cancelling the strip drag clears the highlight without moving any photos")
        try await layout()
        try check(strip.convert(strip.bounds, to: pane) == idleStrip && strip.registeredDraggedTypes.isEmpty
                  && visibleRows() == initialRows && strip.quickGroupTargetY == nil,
                  "Cancel restores the controls and original layout")
        try payload(selected + [staleID])
        try await layout()
        try check(strip.convert(strip.bounds, to: pane) == idleStrip && strip.registeredDraggedTypes.isEmpty,
                  "A foreign drag never hides the toolbar")
        try check(strip.draggingEntered(drag).isEmpty && !strip.performDragOperation(drag),
                  "The strip rejects a partial or foreign selection")
        try payload(selected)
        pasteboard.setString(UUID().uuidString, forType: ProjectPhotoGroupDragPayload.type)
        try check(strip.draggingEntered(drag).isEmpty && !strip.performDragOperation(drag),
                  "A group reorder never creates a new group in the strip")
        try payload(Array(selected.reversed()))
        try await layout()
        point(pane, CGPoint(x: activeStrip.minX + 3, y: activeStrip.midY + activeStrip.height / 4))
        try check(nativeDestination(hitAtPointer()) === strip, "The seam accepts drops well away from the hint")
        try check(strip.draggingEntered(drag) == .move && strip.prepareForDragOperation(drag)
                  && strip.performDragOperation(drag) && !strip.isDropTarget,
                  "Releasing near the outer material edge of the destination creates a group")
        ProjectMaterialDragState.shared.assetIDs = []
        try await layout()
        try check(hasExpectedGroup() && strip.convert(strip.bounds, to: nil) == anchor,
                  "Drop creates group fifteen without displacing the strip or changing photo order")
        try check(list.contentView.bounds.maxY >= doc.bounds.maxY - 8,
                  "A successful drop reveals the appended group")
        try check(fixtureLibrary.flushPendingSaves(), "New groups save successfully")
        let verified = ProjectLibraryStore(projectsDirectory: fixtureDirectory)
        verified.openProject(id: sample.id)
        try check(verified.currentProject?.groups == fixtureLibrary.currentProject?.groups,
                  "Reopening the project retains the newly created group")
        // Verify the same control still works at the wide setting and in dark mode.
        prefs.set(560.0, forKey: "projectLibrary.groupSidebarWidth")
        window.appearance = NSAppearance(named: .darkAqua)
        try await layout()
        try check(list.bounds.width >= 550 && strip.bounds.size == anchor.size,
                  "The strip keeps its width when the sidebar grows")
        guard let photoRow = descendants(of: pane, matching: ProjectPhotoGroupContainerView.self)
                .first(where: { $0.assetIDs == Set(selected) })?.scrollView.documentView as? ProjectMaterialDocumentView
        else { throw NSError(domain: "GroupHeader", code: 3) }
        try pressReturn(photoRow)
        try await layout()
        try check(hasExpectedGroup(), "Return does not recreate an existing whole photo group")
        photoRow.onFocus?()
        photoRow.onSelectionChange?([firstID])
        try await layout()
        drag.source = photoRow
        let wideStrip = strip.convert(strip.bounds, to: pane)
        let wideOffset = list.contentView.bounds.origin
        try payload([firstID])
        try await layout()
        let wideDrop = strip.convert(strip.bounds, to: pane)
        try check(wideDrop == wideStrip && list.contentView.bounds.origin == wideOffset,
                  "Starting a drag in a wide sidebar keeps the scroll position")
        prefs.set(340.0, forKey: "projectLibrary.groupSidebarWidth")
        try await layout()
        let resizedDrop = strip.convert(strip.bounds, to: pane)
        point(pane, CGPoint(x: wideDrop.midX, y: wideDrop.midY))
        try check(resizedDrop.width == wideDrop.width && resizedDrop.minX > wideDrop.maxX
                  && nativeDestination(hitAtPointer()) !== strip && !strip.prepareForDragOperation(drag),
                  "The drop strip follows the resized split and releases its old area")
        prefs.set(560.0, forKey: "projectLibrary.groupSidebarWidth")
        try await layout()
        point(pane, CGPoint(x: wideDrop.midX, y: wideDrop.midY))
        try check(nativeDestination(hitAtPointer()) === strip && strip.draggingEntered(drag) == .move
                  && strip.quickGroupTargetY != nil, "The resized destination accepts a single photo")
        try await layout()
        try preview("wide-dark")
        strip.draggingExited(drag)
        try check(strip.quickGroupTargetY == nil, "Leaving the seam clears its marker")
        try check(strip.draggingEntered(drag) == .move && strip.performDragOperation(drag),
                  "A single photo can split off from an existing group at the seam")
        ProjectMaterialDragState.shared.assetIDs = []
        try await layout()
        let split = fixtureLibrary.currentProject?.groups ?? []
        try check(split.count == 16 && split.last?.assetIDs == [firstID] &&
                  split[14].assetIDs == Array(selected.dropFirst()), "Splitting a group leaves the other members in order")
        try check(list.contentView.bounds.maxY >= doc.bounds.maxY - 8,
                  "Dropping a subset reveals the appended row in the wide sidebar")
        fixtureLibrary.undoLastEdit()
        try check(hasExpectedGroup() && fixtureLibrary.flushPendingSaves(), "Undo of a strip split restores both source and target")
        try await layout()
        guard let restoredRow = descendants(of: pane, matching: ProjectPhotoGroupContainerView.self)
            .first(where: { $0.assetIDs == Set(selected) })?.scrollView.documentView as? ProjectMaterialDocumentView
        else { throw NSError(domain: "GroupHeader", code: 5) }
        restoredRow.onFocus?()
        restoredRow.onSelectionChange?([firstID])
        try await layout()
        try pressReturn(restoredRow)
        try await layout()
        let viaReturn = fixtureLibrary.currentProject?.groups ?? []
        try check(viaReturn.count == 16 && viaReturn.last?.assetIDs == [firstID]
                  && viaReturn[14].assetIDs == Array(selected.dropFirst()), "The shortcut also splits a selected subset")
        try check(list.contentView.bounds.maxY >= doc.bounds.maxY - 8,
                  "Return reveals the split-off group in the wide sidebar")
        fixtureLibrary.undoLastEdit()
        try check(hasExpectedGroup(), "Undo restores the original group after a keyboard split")
        window.orderOut(nil)
        try check(!window.isVisible, "The test window is dismissed")
        return checks
    }

    private static func descendants<T: NSView>(of root: NSView, matching type: T.Type) -> [T] {
        root.subviews.flatMap { child in
            (child as? T).map { [$0] } ?? descendants(of: child, matching: type)
        }
    }
}

private final class FlippedBlankDropView: NSView {
    override var isFlipped: Bool { true }
}

private struct BlankDropFixture: View {
    let isActive: Bool
    let validIDs: Set<UUID>
    var library: ProjectLibraryStore? = nil
    var groupID = UUID()
    var members: [ProjectAsset] = []
    var body: some View {
        ScrollView {
            LazyVStack {
                if let library {
                    ProjectPhotoGroupRow(library: library,
                                         group: ProjectPhotoGroup(id: groupID, assetIDs: members.map(\.id)),
                                         members: members, thumbnailSize: 80, selection: .constant([]),
                                         isSelected: false, isActive: isActive, canMoveUp: false, canMoveDown: false,
                                         onChoose: {}, onClearSelection: {}, onFocus: {}, onSend: { _, _ in },
                                         showDropLineBefore: false, showDropLineAfter: false,
                                         onGroupDragBegan: {}, onGroupDragEnded: {}, onGroupDragHover: { _, _ in false },
                                         onGroupDragExit: {}, onDropGroup: { _, _ in false }, onAssetDropTargetChange: { _ in })
                } else {
                    Text("拖入照片，拼一组").padding(30)
                }
            }.frame(maxWidth: .infinity)
                .projectGroupBlankDrop(isActive: isActive, validAssetIDs: validIDs, onCreateGroup: { _ in true })
        }
    }
}

@MainActor private final class BlankPhotoDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var source: AnyObject?
    var draggingSource: Any? { source }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation = CGPoint.zero
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(pasteboard: NSPasteboard, source: AnyObject?) {
        draggingPasteboard = pasteboard
        self.source = source
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
