import AppKit
import Combine
import SwiftUI

/// Real editor tabs and native scroll views with isolated paper data.
@MainActor enum SidebarOverlayScrollRegressionTests {
    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }

        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidebar-scroll-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PaperLibraryStore(directory: directory, trashOnDelete: false)
        let suite = "paper-sidebar-tests-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let folder = library.createFolder(named: "红色", parentID: nil)!
        let nested = library.createFolder(named: "婚礼", parentID: folder)!
        let leaf = library.createFolder(named: "00 中式", parentID: nested)!
        let sibling = library.createFolder(named: "西式", parentID: nested)!
        let nestedItem = library.createColor(named: "01", color: .systemOrange, parentID: leaf)!
        let western = library.createColor(named: "西式", color: .white, parentID: sibling)!
        for index in 2...23 {
            let color = NSColor(calibratedHue: CGFloat(index) / 25, saturation: 0.24, brightness: 0.93, alpha: 1)
            _ = library.createColor(named: String(format: "%02d", index), color: color, parentID: nested)
        }
        let recentPaper = library.createColor(named: "最近使用", color: .systemBlue, parentID: nil)!
        // A new PNG without library color metadata is an image, even if its pixels are a solid color.
        let imageURL = directory.appendingPathComponent("00 图片.png")
        try FileManager.default.copyItem(at: library.url(for: nestedItem), to: imageURL)
        library.load()
        let imported = library.items.first { $0.fileName == imageURL.lastPathComponent }!
        let sidebarState = SidebarScrollTestState()
        let store = CanvasStore()
        store.mutate { document in
            document.layers = (0..<20).map { index in
                CanvasLayer(name: "照片 \(index)", kind: .photo, center: .zero,
                            size: CGSize(width: 100, height: 100))
            }
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 304, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: SidebarScrollFixture(store: store, library: library,
                                                               recentIDs: [recentPaper.id], state: sidebarState,
                                                               preferences: preferences))
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        await settle(host)

        func click(_ point: CGPoint, in target: NSView? = nil) async {
            let view = target ?? host
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                await settle(view)
            }
        }
        let adjustments = CGPoint(x: 78, y: 16)
        let papers = CGPoint(x: 226, y: 16)
        try check(descendants(of: host, matching: PaperLibraryDragView.self).isEmpty,
                  "The initial adjustment page does not load the paper grid")
        guard let settings = descendants(of: host, matching: NSScrollView.self).first(where: {
            $0.hasVerticalScroller && !($0.documentView is CanvasLayersTableView)
        }) else { throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 3) }
        settings.documentView?.scroll(CGPoint(x: 0, y: 73))
        await settle(host)
        let initialY = settings.contentView.bounds.minY
        try check(initialY > 0, "Adjustment content scrolls independently")
        await click(papers)
        let tiles = descendants(of: host, matching: PaperLibraryDragView.self).filter { $0.isEnabled }
        guard let tile = tiles.first(where: { $0.node == .item(nestedItem.id) }),
              let paperScroll = tile.enclosingScrollView else {
            throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "All papers must include nested folder contents without expanding a folder"])
        }
        let large = tiles.filter { $0.bounds.height > 70 }
        let firstRow = large.filter { abs($0.convert($0.bounds, to: host).minY - tile.convert(tile.bounds, to: host).minY) < 1 }
        try check(firstRow.count == 3 && large.allSatisfy { abs($0.bounds.width - $0.bounds.height) < 1 },
                  "All papers use three square thumbnails across")
        try check(!tiles.contains { $0.node == .item(recentPaper.id) && $0.bounds.width < 60 },
                  "History takes no room in the main grid")
        let frame = tile.convert(tile.bounds, to: host)
        await click(CGPoint(x: frame.midX, y: frame.midY))
        try check(sidebarState.selected == nestedItem.id && tile.isEnabled,
                  "Clicking a nested paper applies it and keeps the paper tab active")
        try check(tile.convert(tile.bounds, to: host) == frame,
                  "Updating paper history does not move thumbnails while choosing a paper")
        paperScroll.documentView?.scroll(CGPoint(x: 0, y: 157))
        await settle(host)
        let paperY = paperScroll.contentView.bounds.minY
        try check(paperY > 0, "The paper page scrolls")
        await click(adjustments)
        try check(!tile.isEnabled && abs(settings.contentView.bounds.minY - initialY) < 1,
                  "Returning to adjustments preserves the offset and disables hidden drag targets")
        await click(papers)
        try check(abs(paperScroll.contentView.bounds.minY - paperY) < 1,
                  "Returning to the paper page preserves its independent position")
        func visiblePapers() -> Set<UUID> {
            Set(descendants(of: host, matching: PaperLibraryDragView.self).compactMap { view in
                guard view.isEnabled, case .item(let id) = view.node else { return nil }
                return id
            })
        }

        func categories() -> [UUID] {
            descendants(of: host, matching: PaperLibraryDragView.self).compactMap { view in
                guard view.isEnabled, case .folder(let id) = view.node else { return nil }
                return id
            }
        }

        func selectCategory(_ id: UUID) async throws {
            guard let tab = descendants(of: host, matching: PaperLibraryDragView.self)
                .first(where: { $0.node == .folder(id) && $0.isEnabled }) else {
                throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "Missing paper folder tab"])
            }
            let bounds = tab.convert(tab.bounds, to: host)
            await click(CGPoint(x: bounds.midX, y: bounds.midY))
        }

        func paperList() -> NSScrollView? {
            descendants(of: host, matching: PaperLibraryDragView.self).first {
                if case .item = $0.node { return $0.isEnabled }
                return false
            }?.enclosingScrollView
        }

        func scrollPapers(to y: CGFloat) async throws {
            paperList()?.documentView?.scroll(CGPoint(x: 0, y: y))
            await settle(host)
            try check(abs((paperList()?.contentView.bounds.minY ?? -1) - y) < 1, "Folder scrolls to \(y)")
        }

        func checkPosition(_ y: CGFloat) throws {
            let actual = paperList()?.contentView.bounds.minY ?? -1
            try check(abs(actual - y) < 1, "Expected saved paper offset \(y) but got \(actual)")
        }

        let back = CGPoint(x: 29, y: 66)
        let history = CGPoint(x: 252, y: 66)
        try check(categories() == [folder], "The root shows only direct child folders")
        await click(history)
        try check(visiblePapers() == [nestedItem.id, recentPaper.id] && categories().isEmpty,
                  "History opens on demand without filtering by folder")
        await click(history)
        try checkPosition(paperY)

        try await selectCategory(folder)
        try checkPosition(0)
        let categoryItems = visiblePapers()
        try check(categories() == [nested] && categoryItems.contains(nestedItem.id) && categoryItems.count > 1 &&
                  !categoryItems.contains(imported.id) && !categoryItems.contains(recentPaper.id),
                  "A branch shows its own subtree and one level of folder tabs")
        try await scrollPapers(to: 82)
        try await selectCategory(nested)
        try checkPosition(0)
        try check(categories() == [leaf, sibling], "A second branch replaces the first level without adding rows")
        let branch = PaperFolderLevel(selection: nested, folders: library.folders)
        try check(branch.fullPath == "纸张库 / 红色 / 婚礼" && branch.parentID == folder &&
                  branch.path.dropLast().map(\.id) == [folder], "Hover path and ancestor jump targets match the directory")
        let backControl = descendants(of: host, matching: PaperLibraryDragView.self).first {
            if case .breadcrumbFolder(let id) = $0.destination?.target { return id == folder }
            return false
        }
        try check(backControl?.toolTip == branch.fullPath, "The native back control shows the complete folder path")
        let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: host.convert(back, to: nil),
                                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1)!
        let ancestors = backControl?.menu(for: rightClick)
        try check(ancestors?.items.map(\.title) == ["纸张库", "红色"], "The path menu offers every ancestor")
        ancestors?.performActionForItem(at: 1)
        await settle(host)
        try check(categories() == [nested], "Choosing a parent in the menu opens its folder")
        try checkPosition(82)
        try await selectCategory(nested)
        let nextBack = descendants(of: host, matching: PaperLibraryDragView.self).first { $0.toolTip == branch.fullPath }
        nextBack?.menu(for: rightClick)?.performActionForItem(at: 0)
        await settle(host)
        try check(categories() == [folder], "The root shortcut skips intermediate levels")
        try checkPosition(paperY)
        try await selectCategory(folder)
        try await selectCategory(nested)
        try await scrollPapers(to: 213)
        try await selectCategory(leaf)
        try check(visiblePapers() == [nestedItem.id] && categories() == [leaf, sibling],
                  "A leaf filters papers and keeps sibling tabs")
        try await selectCategory(sibling)
        try check(visiblePapers() == [western.id], "Sibling leaves switch in a single click")
        await click(adjustments)
        await click(papers)
        try check(visiblePapers() == [western.id], "The active folder survives switching inspector tabs")
        await click(history)
        try check(visiblePapers() == [nestedItem.id, recentPaper.id], "History includes papers outside the selected leaf")
        await click(back)
        try check(visiblePapers() == [western.id], "Closing history restores the selected leaf")

        let all = descendants(of: host, matching: PaperLibraryDragView.self).first { view in
            guard case .folder(let id) = view.destination?.target else { return false }
            return view.node == nil && id == nested
        }
        if let all {
            let bounds = all.convert(all.bounds, to: host)
            await click(CGPoint(x: bounds.midX, y: bounds.midY))
        }
        try checkPosition(213)
        await click(back)
        try checkPosition(82)
        await click(back)
        try checkPosition(paperY)
        try check(categories() == [folder], "Back returns to the root one level at a time")
        try await selectCategory(folder)
        try await selectCategory(nested)
        try checkPosition(213)
        try await selectCategory(leaf)
        try check(library.renameFolder(id: leaf, to: "国风"), "Renaming a leaf succeeds")
        await settle(host)
        try check(visiblePapers() == [nestedItem.id], "Renaming a folder keeps it selected")
        let target = PaperLibraryDropDestination(target: .folder(leaf), library: library)
        try check(target.move(.item(imported.id), to: .insideFolder(leaf)), "Drop moves an image into a folder")
        await settle(host)
        try check(visiblePapers() == [nestedItem.id, imported.id], "Dropping onto a folder updates its contents")
        library.removeFolder(id: leaf)
        await settle(host)
        try check(categories() == [sibling] && !visiblePapers().contains(nestedItem.id),
                  "Removing the selected folder falls back to the nearest surviving parent")
        try checkPosition(213)
        await click(back)
        await click(back)
        try checkPosition(paperY)
        await click(adjustments)

        let scrolls = descendants(of: host, matching: NSScrollView.self).filter(\.hasVerticalScroller)
        try check(scrolls.count == 3, "The outer sidebar, paper library and canvas layers each have a scroll view (found \(scrolls.count))")
        let reference = ProjectOverlayScrollView(frame: .zero)
        func verify(_ label: String) throws {
            for scroll in scrolls {
                try check(scroll.scrollerStyle == .overlay && scroll.autohidesScrollers,
                          "\(label): sidebar scrollbars use overlay geometry and auto-hide")
                try check(type(of: scroll.verticalScroller!) == type(of: reference.verticalScroller!) &&
                          scroll.verticalScroller?.controlSize == .small,
                          "\(label): sidebar thumbs use the same thin native scroller as project materials")
                try check(abs(scroll.contentView.bounds.width - scroll.bounds.width) < 0.5,
                          "\(label): the scrollbar reserves no width from its content")
            }
        }
        try verify("Overflowing sidebar")
        let widths = scrolls.map { $0.contentView.bounds.width }
        for scroll in scrolls { scroll.flashScrollers() }
        await settle(host)
        try check(zip(scrolls, widths).allSatisfy { abs($0.contentView.bounds.width - $1) < 0.5 },
                  "Showing the thumbs never changes any sidebar content width")

        for scroll in scrolls { scroll.scrollerStyle = .legacy }
        await settle(host)
        try verify("After AppKit requests legacy scrollbars")

        window.setContentSize(CGSize(width: 304, height: 1000))
        await settle(host)
        try verify("Sidebar fits vertically")
        try check(zip(scrolls, widths).allSatisfy { abs($0.contentView.bounds.width - $1) < 0.5 },
                  "Crossing the vertical overflow threshold leaves all content widths unchanged")

        window.setContentSize(CGSize(width: 304, height: 360))
        store.mutate { $0.layers = Array($0.layers.prefix(1)) }
        await settle(host)
        try verify("Short layer list")
        try check(zip(scrolls, widths).allSatisfy { abs($0.contentView.bounds.width - $1) < 0.5 },
                  "Removing overflowing layers does not resize the layer or paper columns")

        guard let layerScroll = scrolls.first(where: { $0.documentView is CanvasLayersTableView }),
              let table = layerScroll.documentView as? CanvasLayersTableView else {
            throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 2)
        }
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try check(store.selectedID == store.document.layers.first?.id,
                  "The overlay scrollbar preserves native layer selection")
        for scroll in scrolls where scroll.documentView!.bounds.height > scroll.contentView.bounds.height {
            scroll.documentView!.scroll(CGPoint(x: 0, y: 50))
            try check(scroll.contentView.bounds.minY > 0, "Overflowing sidebar content remains scrollable")
        }
        await click(papers)
        try await selectCategory(folder)
        try await selectCategory(nested)
        try await scrollPapers(to: 182)
        window.contentView = nil
        let reopened = NSHostingView(rootView: PaperLibrarySidebar(
            library: library, context: .freeCanvas, isActive: true, isVisible: true, isApplying: false,
            recentIDs: [], appliedID: nil, onUse: { _ in }, onAddLayer: nil,
            onImageReplaced: { _, _, _ in }, preferences: preferences))
        window.contentView = reopened
        await settle(reopened)
        let restored = descendants(of: reopened, matching: PaperLibraryDragView.self)
        try check(restored.contains { $0.node == .folder(sibling) },
                  "Reopening the inspector restores its last folder")
        let restoredY = restored.first { $0.bounds.height > 70 }?.enclosingScrollView?.contentView.bounds.minY
        try check(abs((restoredY ?? -1) - 182) < 1,
                  "Reopening preserves a partially scrolled row even after immediate dismissal")
        // Overflow the actual folder strip after a live Finder refresh.
        for index in 1...15 {
            try FileManager.default.createDirectory(at: library.url(for: nested)
                .appendingPathComponent("长文件夹名称 \(index)"), withIntermediateDirectories: false)
        }
        library.load()
        await settle(reopened)
        let rows = descendants(of: reopened, matching: PaperLibraryDragView.self)
        guard let strip = rows.first(where: { if case .folder = $0.node { return true }; return false })?.enclosingScrollView,
              let gallery = rows.first(where: { $0.bounds.height > 70 })?.enclosingScrollView else {
            throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 6)
        }
        let galleryY = gallery.contentView.bounds.minY
        func wheel(_ amount: CGFloat, point: CGPoint, precise: Bool = false) async {
            let event = PaperTestWheel()
            event.target = window
            event.point = reopened.convert(point, to: nil)
            event.delta = amount
            event.precise = precise
            NSApp.sendEvent(event)
            await settle(reopened)
        }
        let onTab = CGPoint(x: 120, y: 22)
        await wheel(-1, point: onTab)
        let firstOffset = strip.contentView.bounds.minX
        try check(firstOffset > 0 && gallery.contentView.bounds.minY == galleryY,
                  "Wheel down scrolls folder tabs right without scrolling the paper grid")
        await wheel(-9, point: onTab, precise: true)
        try check(abs(strip.contentView.bounds.minX - firstOffset - 9) < 1,
                  "Precise scrolling moves the strip in pixels")
        await wheel(100, point: CGPoint(x: 30, y: 22))
        try check(strip.contentView.bounds.minX == 0, "The pinned area scrolls back to the left edge")
        await wheel(-1000, point: onTab)
        try check(abs(strip.contentView.bounds.maxX - (strip.documentView?.bounds.maxX ?? 0)) < 1,
                  "The wheel stops at the last folder")
        try check(gallery.contentView.bounds.minY == galleryY,
                  "Horizontal navigation leaves the gallery at its previous scroll offset")
        let edge = strip.contentView.bounds.minX
        var forwarded = 0
        let fallback = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event is PaperTestWheel else { return event }
            forwarded += 1
            return nil
        }
        defer { if let fallback { NSEvent.removeMonitor(fallback) } }
        await wheel(1, point: CGPoint(x: 120, y: 120))
        try check(forwarded == 1 && strip.contentView.bounds.minX == edge,
                  "Events over thumbnails stay with the gallery")
        let horizontal = PaperTestWheel()
        horizontal.target = window
        horizontal.point = reopened.convert(onTab, to: nil)
        horizontal.sideways = 20
        horizontal.delta = 1
        NSApp.sendEvent(horizontal)
        try check(forwarded == 2 && strip.contentView.bounds.minX == edge,
                  "Native sideways trackpad gestures pass through unchanged")

        // Exercise the actual grid inspector, including its link to library refreshes.
        let gridRoot = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: gridRoot) }
        preferences.set(gridRoot.path, forKey: PaperLibraryLocation.preferenceKey)
        preferences.set(false, forKey: AppPreferences.guideEnabledKey)
        let gridLibrary = PaperLibraryStore(directory: gridRoot, trashOnDelete: false)
        let saved = gridLibrary.createColor(named: "已保存", color: .orange, parentID: nil)!
        let original = gridRoot.appendingPathComponent("图片.png")
        try FileManager.default.copyItem(at: gridLibrary.url(for: saved), to: original)
        gridLibrary.load()
        let picture = gridLibrary.items.first { $0.fileName == original.lastPathComponent }!
        let grid = GridCollageStore(photoCount: 2, aspectRatio: .square)
        let gridHost = NSHostingView(rootView:
            GridCollageView(store: grid, isActive: true, paperLibrary: gridLibrary, paperDefaults: preferences)
                .environmentObject(ProjectEditorBridge()).environmentObject(ProjectLibraryStore(temporarySession: true))
                .defaultAppStorage(preferences).buttonStyle(.appSecondary))
        gridHost.sizingOptions = []
        window.contentView = nil
        window.setContentSize(CGSize(width: 1020, height: 730))
        window.contentView = gridHost
        await settle(gridHost)
        let left = gridHost.bounds.maxX - EditorStyle.sidebarWidth
        let paperTab = CGPoint(x: left + papers.x, y: 80)
        await click(paperTab, in: gridHost)
        guard let well = descendants(of: gridHost, matching: NSColorWell.self).first else {
            throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "Missing instant paper color control"])
        }
        let rowY = well.convert(well.bounds, to: gridHost).midY
        let none = CGPoint(x: left + adjustments.x, y: rowY)
        let solid = CGPoint(x: left + papers.x - 26, y: rowY)
        func applyTile(_ item: PaperLibraryItem) async throws {
            guard let tile = descendants(of: gridHost, matching: PaperLibraryDragView.self)
                .first(where: { $0.node == .item(item.id) && $0.isEnabled }) else {
                throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "Missing grid paper \(item.displayName)"])
            }
            let rect = tile.convert(tile.bounds, to: gridHost)
            await click(CGPoint(x: rect.midX, y: rect.midY), in: gridHost)
            for _ in 0..<40 where grid.isLoading { await settle(gridHost) }
        }
        try await applyTile(picture)
        try check(grid.state.style.backgroundImageURL == original, "Grid applies an image paper")
        await click(none, in: gridHost)
        try check(grid.state.style.paperKind == .none && FileManager.default.fileExists(atPath: original.path),
                  "None detaches the image without deleting the library file")
        await click(CGPoint(x: left + adjustments.x, y: paperTab.y), in: gridHost)
        _ = gridLibrary.createColor(named: "刷新", color: .blue, parentID: nil)
        gridLibrary.load()
        await click(paperTab, in: gridHost)
        try check(grid.state.style.paperKind == .none, "Changing tabs and refreshing cannot restore detached paper")
        await click(solid, in: gridHost)
        try check(grid.state.style.paperKind == .solid, "The solid button immediately restores a fill")
        well.color = NSColor(srgbRed: 0.96, green: 0.78, blue: 0.64, alpha: 1)
        _ = well.sendAction(well.action, to: well.target)
        await settle(gridHost)
        let live = grid.state.style.backgroundColor
        try check(live.red > live.green && live.green > live.blue && gridLibrary.items.count == 3,
                  "The color well updates the collage without creating a library item")
        try await applyTile(saved)
        try check(grid.state.style.paperKind == .library, "Saved colors stay associated with their library item")
        await click(none, in: gridHost)
        try check(grid.state.style.paperKind == .none, "None also clears a saved solid paper")
        await click(solid, in: gridHost)
        try check(grid.state.style.backgroundColor == live, "The instant solid retains the previous custom color")
        await click(none, in: gridHost)
        try check(grid.state.style.paperKind == .none, "None clears an instant solid too")

        // Exercise the same control positions with the native free-canvas inspector.
        let free = CanvasStore()
        let bridge = ProjectEditorBridge()
        let imageData = try Data(contentsOf: original)
        let freeHost = NSHostingView(rootView:
            FreeCanvasView(store: free, isActive: true, paperLibrary: gridLibrary, paperDefaults: preferences)
                .environmentObject(bridge).environmentObject(ProjectLibraryStore(temporarySession: true))
                .defaultAppStorage(preferences).buttonStyle(.appSecondary))
        freeHost.sizingOptions = []
        window.contentView = freeHost
        await settle(freeHost)
        await click(paperTab, in: freeHost)
        guard let freeWell = descendants(of: freeHost, matching: NSColorWell.self).first else {
            throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "Missing free-canvas instant color control"])
        }
        try check(abs(freeWell.convert(freeWell.bounds, to: freeHost).midY - rowY) < 1,
                  "The paper controls line up in both editors")
        await click(solid, in: freeHost)
        try check(free.hasBackground && free.document.hasContent && bridge.status(for: .freeCanvas).hasUnexportedChanges,
                  "A plain color can be previewed and exported before adding a photograph")
        freeWell.color = NSColor(srgbRed: 0.12, green: 0.55, blue: 0.95, alpha: 1)
        _ = freeWell.sendAction(freeWell.action, to: freeWell.target)
        await settle(freeHost)
        let chosen = free.document.background
        try check(chosen.blue > chosen.green && chosen.green > chosen.red && gridLibrary.items.count == 3
                  && PaperRecentHistory.ids(for: .freeCanvas, root: gridRoot, defaults: preferences).isEmpty,
                  "Live custom color does not save a paper or populate recent items")
        func applyFreeTile(_ item: PaperLibraryItem) async throws {
            guard let tile = descendants(of: freeHost, matching: PaperLibraryDragView.self)
                .first(where: { $0.node == .item(item.id) && $0.isEnabled }) else {
                throw NSError(domain: "SidebarOverlayScrollRegressionTests", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "Missing free-canvas paper \(item.displayName)"])
            }
            let rect = tile.convert(tile.bounds, to: freeHost)
            await click(CGPoint(x: rect.midX, y: rect.midY), in: freeHost)
            for _ in 0..<40 where free.isLoading { await settle(freeHost) }
        }
        try await applyFreeTile(picture)
        try check(free.selectedLayer?.paperLibraryID == picture.id && free.paperCount == 1,
                  "A free-canvas library image replaces the instant fill")
        await click(none, in: freeHost)
        let sourceAfterClear = try Data(contentsOf: original)
        try check(free.document.background.alpha == 0 && free.paperCount == 0 && sourceAfterClear == imageData
                  && !bridge.status(for: .freeCanvas).hasUnexportedChanges,
                  "None removes the free-canvas background without modifying the library file")
        await click(CGPoint(x: left + adjustments.x, y: paperTab.y), in: freeHost)
        gridLibrary.load()
        await click(paperTab, in: freeHost)
        try check(free.paperCount == 0 && free.document.background == .clear,
                  "A library refresh and tab switch keep the canvas transparent")
        await click(solid, in: freeHost)
        try check(free.document.background == chosen && free.paperCount == 0,
                  "The free canvas recovers its own last custom color")
        try await applyFreeTile(saved)
        try check(free.selectedLayer?.paperLibraryID == saved.id, "A saved color still behaves as a paper layer")
        await click(none, in: freeHost)
        try check(free.document.background == .clear && free.paperCount == 0
                  && PaperRecentHistory.ids(for: .freeCanvas, root: gridRoot, defaults: preferences) == [saved.id, picture.id],
                  "Clearing saved colors preserves recent library entries in order")
        free.undo()
        try check(free.document.layers.first?.paperLibraryID == saved.id, "Undo restores the saved library association")
        window.orderOut(nil)
        return checks
    }

    private static func settle(_ host: NSView) async {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
    }

    private static func descendants<T: NSView>(of root: NSView, matching type: T.Type) -> [T] {
        root.subviews.flatMap { child in
            ((child as? T).map { [$0] } ?? []) + descendants(of: child, matching: type)
        }
    }

}

@MainActor private struct SidebarScrollFixture: View {
    @ObservedObject var store: CanvasStore
    @ObservedObject var library: PaperLibraryStore
    let recentIDs: [UUID]
    @ObservedObject var state: SidebarScrollTestState
    let preferences: UserDefaults
    var body: some View {
        EditorInspector {
            Text("画布").font(.headline)
            CanvasLayersList(store: store, onCrop: { _ in }, onReplace: { _ in })
                .frame(height: 132)
            Color.clear.frame(height: 520)
        } papers: { visible in
            PaperLibrarySidebar(library: library, context: .freeCanvas, isActive: true, isVisible: visible, isApplying: false,
                                recentIDs: state.selected.map { [$0] + recentIDs } ?? recentIDs,
                                appliedID: state.selected,
                                onUse: { state.selected = $0.id }, onAddLayer: { _ in },
                                onImageReplaced: { _, _, _ in }, preferences: preferences)
        }.background(AppPalette.background)
    }
}

@MainActor private final class SidebarScrollTestState: ObservableObject {
    @Published var selected: UUID?
}

@MainActor private final class PaperTestWheel: NSEvent {
    weak var target: NSWindow?
    var point = CGPoint.zero
    var delta: CGFloat = 0
    var sideways: CGFloat = 0
    var precise = false
    override var window: NSWindow? { target }
    override var type: NSEvent.EventType { .scrollWheel }
    override var locationInWindow: CGPoint { point }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var scrollingDeltaX: CGFloat { sideways }
    override var scrollingDeltaY: CGFloat { delta }
    override var hasPreciseScrollingDeltas: Bool { precise }
}
