import AppKit
import SwiftUI
import ImageIO

// A background test process must opt into SwiftUI's active-app destructive button handling.
@MainActor private final class CanvasTestApplication: NSApplication {
    var testingToolbar = false
    override var isActive: Bool { testingToolbar || super.isActive }
}

/// Supply eligibility for direct handler calls without ordering a window onscreen
/// or changing the application's actual key window.
@MainActor private final class CanvasInteractionTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    var canvasPointer: NSPoint?
    override var mouseLocationOutsideOfEventStream: NSPoint {
        canvasPointer ?? super.mouseLocationOutsideOfEventStream
    }
}

/// Send input through this process's local event monitor only.
private final class CanvasScrollEvent: NSEvent {
    weak var target: NSWindow?
    var point = CGPoint.zero
    var precise = false
    var continuous = false
    var momentum = false
    var pinch: CGFloat = 0
    var modifiers: NSEvent.ModifierFlags = []
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var type: NSEvent.EventType { pinch == 0 ? .scrollWheel : .magnify }
    override var locationInWindow: NSPoint { point }
    override var modifierFlags: NSEvent.ModifierFlags { modifiers }
    override var scrollingDeltaX: CGFloat { 0 }
    override var scrollingDeltaY: CGFloat { precise ? 10 : 1 }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var phase: NSEvent.Phase { continuous ? .changed : [] }
    override var momentumPhase: NSEvent.Phase { momentum ? .changed : [] }
    override var magnification: CGFloat { pinch }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

@main struct CanvasRegressionTests {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) {
            guard condition() else { fatalError("FAIL: " + description) }
            checks += 1
        }
        _ = CanvasTestApplication.shared
        let image = fixture()
        let assets = (0..<3).map { index in
            CanvasLoadedImage(url: URL(fileURLWithPath: "/tmp/photo-\(index).png"), image: image, preview: image)
        }
        let store = CanvasStore()
        store.addLoadedImages(Array(assets.prefix(2)), as: .photo)
        check(store.photoCount == 2, "Multiple photos are imported in input order")
        check(store.document.layers[0].center.x < store.document.layers[1].center.x, "Initial two-photo layout is horizontal")
        let initial = store.document.layers
        store.arrange(horizontal: false, margin: 40, gap: 20, split: 0.35)
        check(store.document.layers[0].center.y < store.document.layers[1].center.y, "Vertical layout orders photos top to bottom")
        check(store.document.layers.allSatisfy { abs($0.size.width / $0.size.height - 1) < 0.001 }, "Quick layouts preserve photo aspect")
        store.undo()
        check(store.document.layers[0].center == initial[0].center, "Undo restores the previous layout")
        store.redo()
        check(store.document.layers[0].center.y < store.document.layers[1].center.y, "Redo restores the vertical layout")
        store.addLoadedImages([assets[2]], as: .photo)
        check(store.photoCount == 3, "A third photo can be added")
        store.arrange(horizontal: true, margin: 40, gap: 24, split: 0.5)
        check(store.document.layers[0].center.x < store.document.layers[1].center.x &&
              store.document.layers[1].center.x < store.document.layers[2].center.x, "Three-photo quick layout stays in order")
        store.selectedID = store.document.layers[1].id
        let layerID = store.selectedID!
        let before = store.selectedLayer!.center
        store.beginContinuousChange()
        store.editSelected { $0.center.x += 20 }
        store.editSelected { $0.center.y += 30 }
        store.endContinuousChange()
        store.undo()
        check(store.selectedLayer!.center == before, "An entire drag is one undo step")
        store.toggleLock(layerID)
        store.editSelected { $0.center.x = 900 }
        store.deleteSelected()
        check(store.selectedLayer!.center == before && store.photoCount == 3, "Locked photos cannot move or be deleted")
        store.arrange(horizontal: false, margin: 40, gap: 24, split: 0.5)
        check(store.selectedLayer!.center == before, "Quick layout leaves locked photos in place")
        store.toggleLock(layerID)
        store.centerSelected()
        check(store.selectedLayer!.center == CGPoint(x: 400, y: 300), "Center uses the canvas center")
        store.fitSelected(fill: true)
        check(store.selectedLayer!.size.width >= 800 && store.selectedLayer!.size.height >= 600, "Fill covers the entire canvas")
        store.duplicateSelected()
        check(store.photoCount == 4 && store.selectedID != layerID, "Duplicate has a new identity")
        store.addPaper(.fiber)
        check(store.document.layers.first!.kind == .paper && store.selectedLayer!.texture != nil, "Paper is inserted behind photos")
        store.editSelected { $0.rotation = 27; $0.center.x -= 100 }
        let paper = store.selectedLayer!
        store.arrange(horizontal: true, margin: 40, gap: 24, split: 0.5)
        check(store.selectedLayer!.center == paper.center && store.selectedLayer!.rotation == 27, "Photo layouts do not rearrange paper")
        store.clear()
        store.undo()
        check(store.photoCount == 4 && store.document.layers.count == 5, "Clearing the canvas can be undone")
        store.resizeCanvas(CGSize(width: 1200, height: 800))
        check(store.document.size == CGSize(width: 1200, height: 800), "Custom canvas dimensions are applied")
        let point = CGPoint(x: 12, y: 35), center = CGPoint(x: 150, y: 200)
        let rotated = CanvasGeometry.worldPoint(point, center: center, rotation: 31)
        let inverse = CanvasGeometry.localPoint(rotated, center: center, rotation: 31)
        check(hypot(point.x - inverse.x, point.y - inverse.y) < 0.001, "Rotated hit testing returns the original local point")

        // A four-row source with red at the top and blue at the bottom detects flipped exports.
        var doc = CanvasDocument()
        doc.size = CGSize(width: 200, height: 200)
        doc.layers = [CanvasLayer(name: "Orientation", kind: .photo, image: image, previewImage: image,
                                  center: CGPoint(x: 100, y: 100), size: doc.size)]
        let snapshot = CanvasRenderSnapshot(doc)
        let output = try CanvasRenderer.makeImage(snapshot, width: 200)
        check(pixel(output, x: 100, y: 20).r > 240 && pixel(output, x: 100, y: 20).b < 20, "Photo top remains at the top in export")
        check(pixel(output, x: 100, y: 180).b > 240 && pixel(output, x: 100, y: 180).r < 20, "Photo bottom remains at the bottom in export")
        var previewDoc = doc
        previewDoc.layers[0].center = CGPoint(x: 160, y: 100)
        previewDoc.layers[0].rotation = 90
        let shifted = try CanvasRenderer.makeImage(CanvasRenderSnapshot(previewDoc, preview: true), width: 200)
        check(pixel(shifted, x: 20, y: 100).r > 240 && pixel(shifted, x: 20, y: 100).g > 240, "A moved photo exposes the canvas background")
        let exported = try CanvasRenderer.makeImage(CanvasRenderSnapshot(previewDoc), width: 200)
        check(pixel(shifted, x: 140, y: 80) == pixel(exported, x: 140, y: 80), "Preview and export agree on rotated geometry")
        doc.layers.append(CanvasLayer(name: "Red paper", kind: .paper, center: CGPoint(x: 100, y: 100),
                                      size: CGSize(width: 80, height: 80), color: CanvasColor(.red)))
        let overlay = try CanvasRenderer.makeImage(CanvasRenderSnapshot(doc), width: 200)
        let overlayPixel = pixel(overlay, x: 100, y: 120)
        check(overlayPixel.b > 200 && overlayPixel.r < 50,
              "Paper remains below the photo layer")
        doc.layers[1].opacity = 0.5
        let blended = try CanvasRenderer.makeImage(CanvasRenderSnapshot(doc), width: 200)
        check(pixel(blended, x: 100, y: 120).b > 200 && pixel(blended, x: 100, y: 120).r < 50,
              "Paper opacity cannot cover the photo layer")
        let size = try CanvasRenderer.outputSize(for: CanvasRenderSnapshot(store.document), width: 2400)
        check(size == CGSize(width: 2400, height: 1600), "Export size follows canvas aspect ratio")
        do {
            _ = try CanvasRenderer.makeImage(snapshot, width: 0)
            fatalError("Invalid export width was accepted")
        } catch CanvasExportError.invalidSize { checks += 1 }
        do {
            _ = try CanvasRenderer.outputSize(for: snapshot, width: 16384)
            fatalError("Excessive bitmap size was accepted")
        } catch CanvasExportError.tooLarge { checks += 1 }
        for style in CanvasPaperStyle.allCases where style != .plain {
            check(CanvasImageLoader.paperTexture(style) != nil, "Built-in paper texture exists")
        }
        let directory = URL(fileURLWithPath: "/tmp/aoistitcher-canvas-regression", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = directory.appendingPathComponent("canvas.png")
        let jpeg = directory.appendingPathComponent("canvas.jpg")
        try CanvasRenderer.export(snapshot, width: 200, png: true, to: png)
        try CanvasRenderer.export(snapshot, width: 200, png: false, to: jpeg)
        let pngBytes = try Data(contentsOf: png), jpegBytes = try Data(contentsOf: jpeg)
        check(Array(pngBytes.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10], "PNG choice writes PNG bytes")
        check(Array(jpegBytes.prefix(2)) == [255, 216], "JPEG choice writes JPEG bytes")
        check(CanvasImageLoader.load(png)?.image.width == 200, "Exported PNG can be imported again")
        let transparent = CanvasStore()
        transparent.mutate { $0 = previewDoc }
        transparent.clearBackground()
        let clearSnapshot = CanvasRenderSnapshot(transparent.document)
        try CanvasRenderer.export(clearSnapshot, width: 200, png: true, to: png)
        try CanvasRenderer.export(clearSnapshot, width: 200, png: false, to: jpeg)
        let clearBitmap = NSBitmapImageRep(data: try Data(contentsOf: png))!
        let whiteBitmap = NSBitmapImageRep(data: try Data(contentsOf: jpeg))!
        check(clearBitmap.colorAt(x: 15, y: 100)?.alphaComponent == 0
              && clearBitmap.colorAt(x: 140, y: 100)?.alphaComponent == 1,
              "PNG preserves actual uncovered transparency without baking in the checkerboard")
        let matte = whiteBitmap.colorAt(x: 15, y: 100)!.usingColorSpace(.sRGB)!
        check(matte.redComponent > 0.97 && matte.greenComponent > 0.97 && matte.blueComponent > 0.97
              && matte.alphaComponent == 1, "JPEG flattens empty pixels onto white")
        transparent.setBackground(CanvasColor(.green))
        try CanvasRenderer.export(CanvasRenderSnapshot(transparent.document), width: 200, png: true, to: png)
        let solidPixel = NSBitmapImageRep(data: try Data(contentsOf: png))!.colorAt(x: 15, y: 100)!.usingColorSpace(.sRGB)!
        check(solidPixel.greenComponent > 0.9 && solidPixel.redComponent < 0.2 && solidPixel.blueComponent < 0.2
              && solidPixel.alphaComponent == 1, "The selected instant fill reaches the exported file")
        checks += try await testZoomDetail()
        checks += try await testPhotoToolbar(image)
        checks += testWorkspace(image)
        checks += testLayerOrdering(image)
        checks += testLayersList(image)
        checks += testCanvasOrientation(image)
        checks += try CropRegressionTests.run()
        checks += try PreferencesRegressionTests.run()
        checks += try await ProjectLibraryRegressionTests.run()
        checks += try await PaperLibraryRegressionTests.run()
        print("PASS: \(checks) canvas, crop, project, and paper library checks (layouts, history, layers, keyboard, rotation, crop geometry, native gestures, source quality, PNG/JPEG)")
    }

    @MainActor private static func testZoomDetail() async throws -> Int {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: temp) }
        var count = 0
        func check(_ ok: Bool, _ message: String) {
            if !ok { fatalError("Photo detail: " + message) }
            count += 1
        }
        let width = 6000, height = 4000
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in stride(from: 0, to: width, by: 2) { ctx.fill(CGRect(x: x, y: 0, width: 1, height: height)) }
        try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: temp)
        let batch = LongStitchImageBatch([temp])
        let item = batch.items()[0]
        let base = batch.images[0].image
        let id = item.id
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        check(base.width == 768 && item.image.size == full.size, "24MP image imports at preview cost")
        let edit = try await item.forEditing()
        check(edit.image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == width,
              "Crop editor uses full pixels")
        func request(_ frame: CGRect, _ clip: CGRect, _ scale: CGFloat) -> DetailRequest? {
            DetailRequest(url: temp, revision: item.source!.revision, token: id, base: base,
                          frame: frame, visible: clip, scale: scale)
        }
        let small = CGRect(x: 0, y: 0, width: 600, height: 400)
        check(request(small, small, 1) == nil && request(small, small, 2)?.limit == 1280,
              "Retina demand is based on physical pixels")
        check(request(full, full.offsetBy(dx: 7000, dy: 0), 2) == nil, "Skip offscreen photos")
        let visible = CGRect(x: 2000, y: 1000, width: 1200, height: 900)
        let plan = request(full, visible, 1)!
        let tile = await DetailDecoder.shared.tile(plan)!
        check(tile.rect(in: full).contains(visible) && tile.image.width < 1400 && tile.image.width > 1200,
              "Retain visible original pixels and guard band")
        func sharp(_ image: CGImage) -> Bool {
            let rep = NSBitmapImageRep(cgImage: image)
            let a = rep.colorAt(x: 10, y: 10)!.usingColorSpace(.sRGB)!.redComponent
            let b = rep.colorAt(x: 11, y: 10)!.usingColorSpace(.sRGB)!.redComponent
            return abs(a-b) > 0.85
        }
        check(sharp(tile.image) && !sharp(base), "Resolve single pixel alternating bars at 1:1")
        let zoom = request(full, visible, 3)!
        let zoomed = await DetailDecoder.shared.tile(zoom)!
        check(sharp(zoomed.image) && zoomed.image.width < tile.image.width, "No upsampling beyond source")
        let jobs = (0..<24).map { index in
            let next = request(full, visible.offsetBy(dx: CGFloat(2 * index), dy: 0), 1)!
            return Task { try? await Task.sleep(for: .milliseconds(200)); return await DetailDecoder.shared.tile(next) }
        }
        jobs.dropLast().forEach { $0.cancel() }
        for job in jobs.dropLast() { check(await job.value == nil, "Stale zoom work cancelled") }
        check(await jobs.last!.value != nil, "Last zoom wins")
        let store = CanvasStore()
        let loaded = CanvasImageLoader.loadPhoto(temp)!
        store.addLoadedImages([loaded], as: .photo)
        var document = store.document
        document.size = full.size
        document.layers[0].center = CGPoint(x: full.midX, y: full.midY)
        document.layers[0].size = full.size
        let snapshot = CanvasRenderSnapshot(document)
        store.mutate { $0 = document }
        store.selectedID = nil
        let box = CGRect(x: 0, y: 0, width: 700, height: 500)
        let window = CanvasInteractionTestWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        let view = CanvasWorkspaceView(frame: box)
        view.store = store
        window.contentView = view
        window.orderBack(nil)
        view.synchronizeDocument()
        func contrast(_ view: NSView) -> CGFloat {
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let row = (0..<30).map {
                bitmap.colorAt(x: bitmap.pixelsWide / 2 + $0, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.sRGB)!.redComponent
            }
            return row.max()! - row.min()!
        }
        let gesture = CanvasScrollEvent()
        gesture.target = window
        gesture.point = CGPoint(x: box.midX, y: box.midY)
        gesture.pinch = 10 / window.backingScaleFactor - 1
        view.magnify(with: gesture)
        let before = contrast(view)
        var after = before
        for _ in 0..<50 where after < 0.8 {
            try await Task.sleep(for: .milliseconds(80))
            after = contrast(view)
        }
        check(before < 0.3 && after > 0.8, "Free canvas becomes sharp after settling (\(before), \(after))")
        view.resetViewport()
        check(contrast(view) < 0.3, "Zooming back out drops detail")
        let scaled = full.applying(.init(scaleX: 1 / window.backingScaleFactor, y: 1 / window.backingScaleFactor))
        let local = scaled.offsetBy(dx: (box.width - scaled.width) / 2, dy: (box.height - scaled.height) / 2)
        let hosted = NSHostingView(rootView:
            AdaptivePhoto(base: base, url: temp, revision: item.source?.revision, token: id, frame: local, visible: box)
                .frame(width: box.width, height: box.height).clipped())
        window.contentView = hosted
        var swiftContrast: CGFloat = 0
        for _ in 0..<50 where swiftContrast < 0.8 {
            try await Task.sleep(for: .milliseconds(80))
            swiftContrast = contrast(hosted)
        }
        check(swiftContrast > 0.8, "SwiftUI grid/long detail visible at native scale (\(swiftContrast))")
        check(sharp(try CanvasRenderer.makeImage(snapshot, width: width)), "Canvas export ignores low preview")
        var options = LongStitchSettings(exportPixels: "4000")
        options.applyMarginMode(.off)
        let layout = LongStitchLayout(aspects: [item.displayAspect], settings: options)
        let rendered = try LongStitchRenderer.render(images: [item.image], layout: layout, settings: options,
                                                      watermarks: [:], sources: [item.source])
        check(sharp(rendered.cgImage(forProposedRect: nil, context: nil, hints: nil)!), "Long export resolves original detail")
        try Data([1]).write(to: temp, options: .atomic)
        check(await DetailDecoder.shared.tile(plan) == nil, "Ignore changed source during preview")
        do { _ = try CanvasRenderer.makeImage(snapshot, width: 300); fatalError("Changed source exported") }
        catch ExportFileError.changedSource { count += 1 }
        do { _ = try LongStitchRenderer.render(images: [item.image], layout: layout, settings: options,
                                                watermarks: [:], sources: [item.source]); fatalError("Changed source exported") }
        catch ExportFileError.changedSource { count += 1 }
        return count
    }

    @MainActor private static func testPhotoToolbar(_ image: CGImage) async throws -> Int {
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            guard condition else { fatalError("FAIL: " + message) }
            checks += 1
        }

        let app = NSApp as! CanvasTestApplication
        app.testingToolbar = true
        defer { app.testingToolbar = false }
        let domain = "photo-toolbar-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        let urls = ["first", "second", "replacement"].map { directory.appendingPathComponent($0 + ".png") }
        let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
        for url in urls { try bytes.write(to: url) }
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        defaults.set(true, forKey: "longStitchPanHintSeen.v1")
        let preferences = LongStitchPreferences(defaults: defaults,
            library: WatermarkLibraryStore(directoryURL: directory.appendingPathComponent("marks")))
        let bridge = ProjectEditorBridge()
        var picked: [URL] = []
        let editor = LongStitchView(chooseReplacement: { url in
            picked.append(url)
            return picked.count == 2 ? urls[2] : nil
        }, preferences: preferences)
            .environmentObject(bridge).environmentObject(ProjectLibraryStore(temporarySession: true))
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: editor)
        let window = CanvasInteractionTestWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 820),
                                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        func settle(until ready: () -> Bool = { true }) async {
            for _ in 0..<150 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(15))
                if ready() { break }
            }
        }
        func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            root.subviews.flatMap { child in
                ((child as? T).map { [$0] } ?? []) + views(type, in: child)
            }
        }
        func center(_ view: NSView) -> CGPoint {
            view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }
        func buttons() -> [ToolbarHintAnchor] {
            views(ToolbarHintAnchor.self, in: host).sorted { center($0).x < center($1).x }
        }
        func click(_ point: CGPoint) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                // Route through the local canvas monitor, not just the SwiftUI button.
                NSApp.sendEvent(event)
                await settle()
            }
        }

        await settle()
        check(bridge.send(operation: .longStitch, urls: Array(urls.prefix(2))), "Import toolbar fixtures")
        guard let scroll = views(NSScrollView.self, in: host).first(where: { $0.documentView is LongStitchDocumentView }),
              let doc = scroll.documentView else { fatalError("Missing long stitch viewport") }
        await settle { bridge.status(for: .longStitch).count == 2 && scroll.magnification < 1 }
        let clip = scroll.contentView
        let fit = scroll.magnification
        let middle = center(clip)
        window.canvasPointer = middle
        let anchor = CGPoint(x: doc.bounds.midX, y: doc.bounds.midY)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        func key(_ char: String, _ code: UInt16, _ type: NSEvent.EventType) {
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!)
        }
        func wheel(precise: Bool = false, trackpad: Bool = false, momentum: Bool = false,
                   pinch: CGFloat = 0, flags: NSEvent.ModifierFlags = []) {
            let event = CanvasScrollEvent()
            event.target = window
            event.point = CGPoint(x: middle.x + 40, y: middle.y - 50)
            event.precise = precise || trackpad || momentum
            event.continuous = trackpad
            event.momentum = momentum
            event.pinch = pinch
            event.modifiers = flags
            NSApp.sendEvent(event)
        }
        // In zoom mode a wheel tick must not interrupt a drag. In pan mode
        // right + wheel intentionally takes over the drag to zoom instead.
        preferences.settings.wheelBehavior = .zoom
        for scale in [fit, 1.4] {
            for shortcut in [nil, .space, .option, .command, .control] as [LongStitchPanKey?] {
                preferences.settings.panMode = shortcut == nil ? .rightMouse : .keyboard
                preferences.settings.panKey = shortcut ?? .space
                LongStitchViewportNavigation.setScale(scale, in: scroll, anchor: anchor)
                await settle()
                let flags = shortcut?.modifierFlags ?? []
                let before = center(doc)
                if shortcut == .space { key(" ", 49, .keyDown) }
                mouse(shortcut == nil ? .rightMouseDown : .leftMouseDown, middle, flags)
                if shortcut == nil {
                    mouse(.rightMouseDragged, CGPoint(x: middle.x + 2, y: middle.y - 2))
                    check(center(doc) == before, "Right-click jitter keeps the long stitch still")
                }
                let end = CGPoint(x: middle.x + 45, y: middle.y - 36)
                mouse(shortcut == nil ? .rightMouseDragged : .leftMouseDragged, end, flags)
                let moved = center(doc)
                check(abs(moved.x - before.x - 45) < 1 && abs(moved.y - before.y + 36) < 1,
                      "Pan follows the pointer at fit and when zoomed in")
                wheel()
                check(scroll.magnification == scale, "Wheel cannot interrupt an active pan")
                if shortcut == .space {
                    key(" ", 49, .keyUp)
                    mouse(.leftMouseDragged, middle)
                    check(center(doc) == moved, "Releasing Space stops panning before mouse-up")
                }
                mouse(shortcut == nil ? .rightMouseUp : .leftMouseUp, end, flags)
            }
        }
        preferences.restoreInteractionDefaults()
        await settle()
        key("q", 12, .keyDown)
        check(abs(scroll.magnification - fit) < 0.001 && hypot(center(doc).x - middle.x, center(doc).y - middle.y) < 1,
              "Q fits and recenters the stitch")
        let initialOrigin = clip.bounds.origin
        wheel()
        check(clip.bounds.origin != initialOrigin && abs(scroll.magnification - fit) < 0.001,
              "After reset a plain wheel pans a stitch without zooming")
        mouse(.rightMouseDown, middle)
        wheel()
        mouse(.rightMouseUp, middle)
        let larger = scroll.magnification
        check(larger > fit, "Right + wheel zooms under the default stitch settings")
        preferences.settings.wheelBehavior = .zoom
        await settle()
        wheel(precise: true)
        let initial = scroll.magnification
        check(initial > larger, "Precise mouse without a gesture phase still uses wheel settings")
        let position = clip.bounds.origin
        wheel(trackpad: true)
        check(clip.bounds.origin != position && scroll.magnification == initial, "Default trackpad pans")
        preferences.settings.wheelBehavior = .pan
        preferences.settings.gestureBehavior = .zoom
        preferences.settings.reverseZoom = true
        await settle()
        let current = clip.bounds.origin
        wheel(flags: .option)
        check(clip.bounds.origin != current && scroll.magnification == initial, "Option does not override wheel pan")
        wheel(trackpad: true)
        let reversed = scroll.magnification
        check(reversed < initial, "Trackpad obeys the selected reverse direction")
        wheel(momentum: true)
        let smaller = scroll.magnification
        check(smaller < reversed, "Momentum follows the gesture settings")
        wheel(pinch: 0.12)
        check(scroll.magnification > smaller, "Pinch is independent of scroll direction")
        preferences.settings.gestureBehavior = .pan
        preferences.settings.zoomSensitivity = 1.75
        let pointer = CGPoint(x: middle.x + 40, y: middle.y - 50)
        for mode in [DragPanMode.rightMouse, .keyboard] {
            preferences.settings.panMode = mode
            preferences.settings.reverseZoom = mode == .keyboard
            await settle()
            key("q", 12, .keyDown)
            let start = doc.convert(pointer, from: nil)
            let initialScale = scroll.magnification
            mouse(.rightMouseDown, pointer)
            wheel(trackpad: true)
            wheel(momentum: true)
            check(scroll.magnification == initialScale, "Holding right does not convert gesture events to wheel zoom")
            wheel()
            let sign: CGFloat = mode == .keyboard ? -1 : 1
            let expected = initialScale * exp(sign * 0.08 * 1.75)
            check(abs(scroll.magnification - expected) < 0.0001, "Right-wheel honors sensitivity and direction")
            wheel(precise: true)
            let after = doc.convert(pointer, from: nil)
            let magnified = scroll.magnification
            check(abs(magnified - expected * exp(sign * 0.08 * 1.75)) < 0.0001 &&
                  hypot(start.x - after.x, start.y - after.y) < 0.1,
                  "Repeated precise wheel zoom stays centered at the pointer")
            let zoomOrigin = clip.bounds.origin
            mouse(.rightMouseDragged, middle)
            check(clip.bounds.origin == zoomOrigin, "A drag after a wheel tick cannot jump back to an old origin")
            mouse(.rightMouseUp, CGPoint(x: -10, y: -20))
            wheel()
            check(scroll.magnification == magnified && clip.bounds.origin != zoomOrigin,
                  "Releasing even outside the canvas restores normal panning")
            let prior = clip.bounds.origin
            mouse(.rightMouseDown, middle)
            mouse(.rightMouseDragged, pointer)
            mouse(.rightMouseUp, pointer)
            check((clip.bounds.origin != prior) == (mode == .rightMouse),
                  "A fresh right drag only moves the canvas in right-drag mode")
            mouse(.rightMouseDown, middle)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            wheel()
            check(scroll.magnification == magnified, "Focus loss cancels a held right button")
        }
        preferences.restoreInteractionDefaults()
        key("q", 12, .keyDown)
        window.canvasPointer = nil
        await settle()
        let acceptedMovesBeforeSelection = window.acceptsMouseMovedEvents
        await click(doc.convert(CGPoint(x: doc.bounds.midX, y: doc.bounds.height / 4), to: nil))
        await settle { buttons().count == 3 }
        let titles = ["裁剪图片或添加水印", "切换图片", "从拼图中删除图片"]
        let anchors = buttons()
        check(anchors.compactMap(\.hint) == titles, "All selected-photo actions have a hint")
        check(window.acceptsMouseMovedEvents, "The selected photo can receive pointer movement")
        func panels() -> [ToolbarHintPanel] {
            (window.childWindows ?? []).compactMap { $0 as? ToolbarHintPanel }
        }
        func move(_ point: CGPoint, expected: String?) {
            // Use the same event route for a continuous sweep as for a direct jump.
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            NSApp.sendEvent(event)
            let shown = panels()
            guard let expected else {
                check(shown.isEmpty, "Leaving the controls dismisses the hint")
                return
            }
            check(shown.count == 1 && shown[0].isVisible && shown[0].label.stringValue == expected,
                  "Moving to a button displays its own hint: " + expected)
            check(shown[0].ignoresMouseEvents && !shown[0].isKeyWindow, "The hint passes clicks through")
            check(!shown[0].frame.contains(window.convertPoint(toScreen: point)), "The hint stays off the button")
        }

        let initialButton = center(anchors[1])
        for index in [0, 1, 2, 1, 0, 2, 2] {
            move(center(anchors[index]), expected: titles[index])
        }
        // A delayed exit from the previous control must not dismiss the new hint.
        let exit = NSEvent.enterExitEvent(with: .mouseExited, location: center(anchors[0]), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!
        NSApp.sendEvent(exit)
        check(panels().first?.label.stringValue == titles[2], "An unrelated exit preserves the latest hint")
        move(CGPoint(x: initialButton.x, y: initialButton.y + 50), expected: nil)
        move(center(anchors[2]), expected: titles[2])
        move(CGPoint(x: (initialButton.x + center(anchors[2]).x) / 2, y: initialButton.y), expected: nil)
        move(initialButton, expected: titles[1])
        check(doc.convert(initialButton, from: nil).y > doc.bounds.midY, "The toolbar overlaps the second photo")
        await click(initialButton)
        check(panels().isEmpty, "A click dismisses the hint")
        check(picked == [urls[0]], "Replacing targets the first photo even when the toolbar overlaps the second")
        move(center(buttons()[1]), expected: titles[1])
        await click(center(buttons()[1]))
        await settle { !bridge.status(for: .longStitch).isBusy && buttons().count == 3 }
        check(picked == [urls[0], urls[0]], "Cancelling preserves the original selection")
        check(buttons().count == 3, "The replacement is selected")
        let previousZoom = scroll.magnification
        LongStitchViewportNavigation.setScale(previousZoom * 0.65, in: scroll,
            anchor: CGPoint(x: doc.bounds.midX, y: doc.bounds.midY))
        await settle { buttons().count == 3 && abs(center(buttons()[1]).y - initialButton.y) > 30 }
        check(buttons().count == 3 && abs(center(buttons()[1]).y - initialButton.y) > 30, "Zoom repositions the toolbar")
        move(initialButton, expected: nil)
        move(center(buttons()[1]), expected: titles[1])
        await click(center(buttons()[1]))
        check(picked.last == urls[2], "The moved toolbar targets the replacement photo")
        let deletePoint = center(buttons()[2])
        move(deletePoint, expected: titles[2])
        await click(deletePoint)
        await settle { bridge.status(for: .longStitch).count == 1 && buttons().isEmpty }
        check(bridge.status(for: .longStitch).count == 1 && buttons().isEmpty, "Delete removes just one photo")
        move(deletePoint, expected: nil)
        check(window.acceptsMouseMovedEvents == acceptedMovesBeforeSelection, "Removing the toolbar restores window settings")
        check(try urls.allSatisfy { try Data(contentsOf: $0) == bytes }, "Editing leaves the original files intact")
        await click(center(doc))
        await settle { buttons().count == 3 }
        check(buttons().count == 3, "The remaining photo can be selected")
        let cropPoint = center(buttons()[0])
        check(!doc.bounds.contains(doc.convert(cropPoint, from: nil)), "The crop button is over the empty background")
        move(cropPoint, expected: titles[0])
        await click(cropPoint)
        await settle { window.attachedSheet?.contentView.map { !views(CropCanvasView.self, in: $0).isEmpty } == true }
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { fatalError("Missing crop editor") }
        check(panels().isEmpty, "The crop sheet opens without a leftover hint")
        move(cropPoint, expected: nil)
        let crop = views(CropCanvasView.self, in: content).first
        check(crop?.store?.item.url == urls[1], "Crop and watermark editor opens for the remaining photo")
        window.endSheet(sheet)
        return checks
    }

    @MainActor private static func testWorkspace(_ image: CGImage) -> Int {
        // Call our own view's event handlers in a hidden test window. No system input is posted.
        var checks = 0
        _ = NSApplication.shared
        let store = CanvasStore()
        let layer = CanvasLayer(name: "Drag fixture", kind: .photo, image: image,
                                center: CGPoint(x: 400, y: 300), size: CGSize(width: 300, height: 200))
        store.mutate { $0.layers = [layer] }
        let view = CanvasWorkspaceView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        let window = CanvasInteractionTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view; view.store = store
        view.snapshot = CanvasRenderSnapshot(store.document, preview: true)
        let scale: CGFloat = 1.125
        let origin = CGPoint(x: 50, y: 62.5)
        func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
            let local = CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
            return NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil),
                                      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func drag(from start: CGPoint, to end: CGPoint) {
            view.mouseDown(with: event(.leftMouseDown, at: start))
            view.mouseDragged(with: event(.leftMouseDragged, at: end))
            view.mouseUp(with: event(.leftMouseUp, at: end))
            view.snapshot = CanvasRenderSnapshot(store.document, preview: true)
        }
        func require(_ condition: Bool, _ description: String) {
            if !condition { fatalError("FAIL: " + description) }
            checks += 1
        }
        let history = store.undoCount
        var cropped: UUID?, replaced: UUID?
        view.onCrop = { cropped = $0.id }
        view.onReplace = { replaced = $0.id }
        drag(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 450, y: 320))
        require(store.selectedLayer!.center == CGPoint(x: 450, y: 320), "Mouse drag moves in canvas coordinates")
        require(cropped == nil && replaced == nil, "Left-clicking and dragging select without opening photo editing")
        require(store.undoCount == history + 1, "Mouse drag records exactly one undo step")
        store.editSelected { $0.rotation = 30 }
        let initial = store.selectedLayer!
        let anchor = CanvasGeometry.worldPoint(CGPoint(x: -150, y: -100), center: initial.center, rotation: 30)
        let corner = CanvasGeometry.worldPoint(CGPoint(x: 150, y: 100), center: initial.center, rotation: 30)
        let target = CanvasGeometry.worldPoint(CGPoint(x: 400, y: 400 / 1.5), center: anchor, rotation: 30)
        drag(from: corner, to: target)
        let resized = store.selectedLayer!
        require(abs(resized.size.width - 400) < 0.01 && abs(resized.size.height - 400 / 1.5) < 0.01,
                "Rotated corner resize preserves aspect ratio")
        let newAnchor = CanvasGeometry.worldPoint(CGPoint(x: -resized.size.width / 2, y: -resized.size.height / 2),
                                                 center: resized.center, rotation: resized.rotation)
        require(hypot(newAnchor.x - anchor.x, newAnchor.y - anchor.y) < 0.01, "Opposite corner stays fixed while resizing")
        let handleLocal = CGPoint(x: 0, y: -resized.size.height / 2 - 26 / scale)
        let rotationStart = CanvasGeometry.worldPoint(handleLocal, center: resized.center, rotation: resized.rotation)
        let rotationEnd = CanvasGeometry.worldPoint(handleLocal, center: resized.center, rotation: resized.rotation + 90)
        drag(from: rotationStart, to: rotationEnd)
        require(abs(store.selectedLayer!.rotation - 120) < 0.01, "Rotation handle adds the dragged angle")
        store.toggleLock(layer.id)
        let lockedCenter = store.selectedLayer!.center
        drag(from: lockedCenter, to: CGPoint(x: lockedCenter.x + 20, y: lockedCenter.y + 20))
        require(store.selectedLayer!.center == lockedCenter, "Locked material ignores mouse dragging")
        view.rightMouseDown(with: event(.rightMouseDown, at: lockedCenter))
        require(cropped == nil && replaced == nil, "Right mouse-down waits to distinguish a click from viewport panning")
        let rightDragEnd = CGPoint(x: lockedCenter.x + 20, y: lockedCenter.y + 20)
        view.rightMouseDragged(with: event(.rightMouseDragged, at: rightDragEnd))
        view.rightMouseUp(with: event(.rightMouseUp, at: rightDragEnd))
        require(store.selectedID == layer.id && cropped == nil && replaced == nil,
                "Right dragging preserves selection without invoking photo editing")
        // Inspect the native menu directly; displaying it would block this harness.
        let lockedMenu = CanvasLayerMenu(layer: store.selectedLayer!, store: store,
                                        onCrop: { cropped = $0.id }, onReplace: { replaced = $0.id })
        require(lockedMenu.items.count == 3 && lockedMenu.items.allSatisfy { !$0.isEnabled },
                "A locked photo's native menu disables crop, replace and delete")
        view.rightMouseDown(with: event(.rightMouseDown, at: CGPoint(x: 10, y: 10)))
        view.rightMouseUp(with: event(.rightMouseUp, at: CGPoint(x: 10, y: 10)))
        require(store.selectedID == layer.id && cropped == nil && replaced == nil,
                "Right-clicking empty canvas preserves selection without invoking photo editing")
        view.disconnect()
        window.close()
        return checks
    }

    @MainActor private static func testLayerOrdering(_ image: CGImage) -> Int {
        var checks = 0
        func check(_ condition: Bool, _ description: String) {
            if !condition { fatalError("FAIL: " + description) }
            checks += 1
        }
        let store = CanvasStore()
        let layers = (0..<5).map { index in
            CanvasLayer(name: "Layer \(index)", kind: index < 2 ? .paper : .photo, image: image,
                        center: CGPoint(x: 100 + index * 20, y: 150), size: CGSize(width: 120, height: 80), rotation: 13)
        }
        store.mutate { $0.layers = layers }
        func order() -> [UUID] { Array(store.document.layers.reversed()).map(\.id) }
        check(store.document.layers.prefix(2).allSatisfy { $0.kind == .paper } &&
              store.document.layers.dropFirst(2).allSatisfy { $0.kind == .photo },
              "Paper layers are normalized below every photo")
        let original = order()
        let paperHistory = store.undoCount
        check(store.moveLayer(layers[0].id, toListInsertionIndex: 0),
              "Paper drops near the photo boundary are clamped to the paper group")
        check(store.document.layers.prefix(2).allSatisfy { $0.kind == .paper } &&
              store.document.layers.dropFirst(2).allSatisfy { $0.kind == .photo },
              "Clamped paper movement keeps the photo boundary intact")
        check(store.undoCount == paperHistory + 1, "Clamped paper movement records one undo step")
        store.undo()
        check(order() == original, "Undo restores the pre-clamp order")
        check(store.moveLayer(layers[0].id, toListInsertionIndex: 3),
              "Paper can be reordered within the paper group")
        check(order().suffix(2) == [layers[0].id, layers[1].id],
              "Paper reorder changes only paper stacking")
        check(store.selectedID == layers[0].id && store.undoCount == paperHistory + 1,
              "Paper reorder records one undo step and preserves selection")
        store.undo()
        check(order() == original, "Undo restores the complete paper stack")
        store.redo()
        check(order().suffix(2) == [layers[0].id, layers[1].id], "Redo restores paper stacking")
        let photoHistory = store.undoCount
        check(store.moveLayer(layers[2].id, toListInsertionIndex: 0),
              "Photo can be reordered within the photo group")
        check(order().prefix(3).allSatisfy { id in layers[2...].contains { $0.id == id } },
              "Photo reorder stays within the photo group")
        check(store.undoCount == photoHistory + 1, "Photo reorder records one undo step")
        check(!store.moveLayer(UUID(), toListInsertionIndex: 1) &&
              !store.moveLayer(layers[2].id, toListInsertionIndex: -1) &&
              !store.moveLayer(layers[2].id, toListInsertionIndex: 6), "Invalid drag IDs and gaps are rejected")
        store.toggleLock(layers[0].id)
        let lockedOrder = order(), lockedHistory = store.undoCount
        check(!store.moveLayer(layers[0].id, toListInsertionIndex: 3) &&
              order() == lockedOrder && store.undoCount == lockedHistory, "Locked materials cannot be reordered")
        return checks
    }

    @MainActor private static func testLayersList(_ image: CGImage) -> Int {
        var checks = 0
        func check(_ condition: Bool, _ description: String) {
            if !condition { fatalError("FAIL: " + description) }
            checks += 1
        }
        let store = CanvasStore()
        let layers = (0..<3).map { index in
            CanvasLayer(name: "List \(index)", kind: .photo, previewImage: image,
                        center: CGPoint(x: 400, y: 300), size: CGSize(width: 200, height: 100))
        }
        store.mutate { $0.layers = layers }
        let table = CanvasLayersTableView(frame: NSRect(x: 0, y: 0, width: 260, height: 180))
        let window = NSWindow(contentRect: table.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        table.store = store
        table.refresh()
        var cropped: UUID?, replaced: UUID?
        table.onCrop = { cropped = $0.id }
        table.onReplace = { replaced = $0.id }
        check(table.numberOfRows == 3, "All material rows are present")
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        check(store.selectedID == layers[1].id && cropped == nil && replaced == nil,
              "Selecting a material row only selects, without opening photo editing")
        // Exercise the same native menu without entering AppKit's popup tracking loop.
        let menu = CanvasLayerMenu(layer: layers[2], store: store,
                                   onCrop: { table.onCrop?($0) }, onReplace: { table.onReplace?($0) })
        check(menu.items.map(\.title) == ["裁剪与水印…", "替换照片…", "删除"]
              && menu.items.allSatisfy(\.isEnabled), "An unlocked photo exposes the three native menu actions")
        menu.performActionForItem(at: 0)
        check(store.selectedID == layers[2].id && cropped == layers[2].id && replaced == nil,
              "The crop menu action selects and edits its own material")
        store.selectedID = layers[0].id
        menu.performActionForItem(at: 1)
        check(store.selectedID == layers[2].id && replaced == layers[2].id,
              "The replace menu action targets its material even when selection has changed")
        store.toggleLock(layers[0].id)
        table.refresh()
        check(table.tableView(table, pasteboardWriterForRow: 2) == nil, "Locked rows do not start a layer drag")
        let writer = table.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem
        check(writer?.string(forType: CanvasLayersTableView.layerPasteboardType) == layers[2].id.uuidString,
              "A layer drag carries its stable material identity")
        store.selectedID = layers[2].id
        table.refresh()
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                                  windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                  isARepeat: false, keyCode: 125)!
        table.keyDown(with: key)
        check(store.document.layers[1].id == layers[2].id && table.selectedRow == 1,
              "Keyboard layer reorder keeps the moved row selected")
        func historyKey(_ modifiers: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                             isARepeat: false, keyCode: 6)!
        }
        table.keyDown(with: historyKey(.command))
        check(store.document.layers.last!.id == layers[2].id && table.selectedRow == 0,
              "Command-Z in the layer list undoes stack changes")
        table.keyDown(with: historyKey([.command, .shift]))
        check(store.document.layers[1].id == layers[2].id && table.selectedRow == 1,
              "Shift-Command-Z in the layer list redoes stack changes")
        window.makeFirstResponder(table)
        check(window.firstResponder === table, "The material list accepts keyboard focus for Delete")
        func deleteKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
                             isARepeat: false, keyCode: keyCode)!
        }
        let deletionHistory = store.undoCount
        table.keyDown(with: deleteKey(51, modifiers: .capsLock))
        check(store.document.layers.count == 2 && !store.document.layers.contains(where: { $0.id == layers[2].id }),
              "Delete removes exactly the selected list material, including with Caps Lock on")
        check(store.selectedID == nil && table.selectedRow == -1 && store.undoCount == deletionHistory + 1,
              "Delete clears selection and records one undo step")
        table.keyDown(with: historyKey(.command))
        check(store.document.layers.count == 3, "Command-Z restores the material deleted from the list")
        store.selectedID = layers[0].id
        table.refresh()
        table.keyDown(with: deleteKey(51))
        check(store.document.layers.count == 3 && store.selectedID == layers[0].id, "Delete leaves locked materials untouched")
        store.toggleLock(layers[0].id)
        table.refresh()
        table.keyDown(with: deleteKey(117, modifiers: [.function, .numericPad]))
        check(store.document.layers.count == 2 && !store.document.layers.contains(where: { $0.id == layers[0].id }),
              "Forward Delete works with Fn and numeric-pad flags")
        let emptySelectionHistory = store.undoCount
        table.keyDown(with: deleteKey(51))
        check(store.undoCount == emptySelectionHistory && store.document.layers.count == 2,
              "Delete with no selected material has no effect")
        window.close()
        return checks
    }

    @MainActor private static func testCanvasOrientation(_ image: CGImage) -> Int {
        var checks = 0
        func check(_ condition: Bool, _ description: String) {
            if !condition { fatalError("FAIL: " + description) }
            checks += 1
        }
        let store = CanvasStore()
        store.resizeCanvas(CGSize(width: 900, height: 600))
        let photo = CanvasLayer(name: "Orientation photo", kind: .photo, image: image,
                                center: CGPoint(x: 300, y: 350), size: CGSize(width: 250, height: 150), rotation: 25)
        let locked = CanvasLayer(name: "Locked paper", kind: .paper, center: CGPoint(x: 80, y: 90),
                                 size: CGSize(width: 150, height: 220), locked: true)
        store.mutate { $0.layers = [locked, photo] }
        store.selectedID = photo.id
        let history = store.undoCount, fitRequests = store.fitRequest
        check(CanvasAspectRatio.matching(store.document.size) == .landscapePhoto, "A 3:2 canvas reports its preset")
        store.swapCanvasOrientation()
        check(store.document.size == CGSize(width: 600, height: 900) && CanvasAspectRatio.matching(store.document.size) == .portraitPhoto,
              "Orientation swap changes 3:2 to 2:3 with the exact width and height exchanged")
        check(store.selectedLayer!.size == photo.size && store.selectedLayer!.rotation == photo.rotation,
              "Orientation swap preserves photo size and rotation")
        check(store.selectedLayer!.center == CGPoint(x: 150, y: 500), "Photo keeps its offset from the canvas center")
        check(store.document.layers[0].center == locked.center && store.document.layers[0].size == locked.size,
              "Orientation swap keeps locked material transforms unchanged")
        check(store.undoCount == history + 1 && store.fitRequest == fitRequests + 1 && store.selectedID == photo.id,
              "Orientation swap records one undo step, refits the viewport and preserves selection")
        let output = try! CanvasRenderer.outputSize(for: CanvasRenderSnapshot(store.document), width: 1200)
        check(output == CGSize(width: 1200, height: 1800), "Export dimensions follow the swapped canvas")
        store.swapCanvasOrientation()
        check(store.document.size == CGSize(width: 900, height: 600) && store.selectedLayer!.center == photo.center && store.selectedLayer!.size == photo.size,
              "Two swaps restore the original canvas and photo without shrinking the photo")
        store.undo()
        check(store.document.size == CGSize(width: 600, height: 900) && CanvasAspectRatio.matching(store.document.size) == .portraitPhoto,
              "Undo restores the portrait canvas and matching ratio")
        store.undo()
        check(store.document.size == CGSize(width: 900, height: 600) && store.selectedLayer!.center == photo.center,
              "Undo restores the original composition")
        store.resizeCanvas(CGSize(width: 777, height: 501))
        store.swapCanvasOrientation()
        check(store.document.size == CGSize(width: 501, height: 777) && CanvasAspectRatio.matching(store.document.size) == .custom,
              "Orientation swap also works with custom dimensions")
        store.resizeCanvas(CGSize(width: 800, height: 800))
        let squareHistory = store.undoCount
        store.swapCanvasOrientation()
        check(store.document.size == CGSize(width: 800, height: 800) && store.undoCount == squareHistory,
              "A square canvas does not create a redundant orientation change")
        for preset in CanvasAspectRatio.allCases where preset != .custom {
            let size = CGSize(width: 900, height: 900 / preset.value!)
            let inverse = CanvasAspectRatio.matching(CGSize(width: size.height, height: size.width))
            check(inverse != .custom && abs(inverse.value! * preset.value! - 1) < 0.000001,
                  "Every aspect-ratio preset has its swapped counterpart")
        }
        return checks
    }

    nonisolated private static func fixture() -> CGImage {
        var bytes: [UInt8] = []
        for row in 0..<4 {
            for _ in 0..<4 { bytes += row < 2 ? [255, 0, 0, 255] : [0, 0, 255, 255] }
        }
        return CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    nonisolated private struct Pixel: Equatable { var r: Int; var g: Int; var b: Int }
    nonisolated private static func pixel(_ image: CGImage, x: Int, y: Int) -> Pixel {
        let bytes = CFDataGetBytePtr(image.dataProvider!.data!)!
        let index = y * image.bytesPerRow + x * 4
        return Pixel(r: Int(bytes[index]), g: Int(bytes[index + 1]), b: Int(bytes[index + 2]))
    }
}
