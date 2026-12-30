import AppKit

@MainActor enum GuideRegressionTests {
    private final class PracticeWindow: NSWindow {
        var pointer: NSPoint = .zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
        override var isKeyWindow: Bool { true }
    }

    static func run() throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
            guard condition() else {
                throw NSError(domain: "GuideRegressionTests", code: checks, userInfo: [NSLocalizedDescriptionKey: reason])
            }
            checks += 1
        }
        let domain = "AoiStitcher-guide-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        let output = root.appendingPathComponent("导出", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? files.removeItem(at: root)
        }
        let library = WatermarkLibraryStore(directoryURL: root.appendingPathComponent("watermarks"))
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        let preferences = LongStitchPreferences(defaults: defaults, library: library)
        func read() -> GuideSetup { GuideSetup(defaults: defaults, long: preferences.settings) }
        let initial = read()
        try check(initial.recommendedDevice == .mouse, "A fresh installation starts with right drag")
        try check(initial[.longStitch].input.wheelBehavior == .pan &&
                  initial[.longStitch].actions.contains("按住右键滚动可缩放") &&
                  initial[.freeCanvas].input.wheelBehavior == .zoom,
                  "Fresh mouse defaults pan a stitch, retain temporary zoom and zoom the free canvas")
        for workspace in AppWorkspace.allCases {
            try check(initial[workspace].output == ExportDraft.standard(for: workspace), "Use live default for \(workspace)")
        }
        defaults.set(root.path, forKey: AppPreferences.lastExportFolderKey)
        defaults.set(true, forKey: AppPreferences.skipGroupingPromptKey)
        defaults.set(false, forKey: AppPreferences.guideEnabledKey)
        defaults.set(7, forKey: AppPreferences.guideSeenKey)
        defaults.set(1.35, forKey: AppPreferences.canvasZoomSensitivityKey)
        defaults.set(true, forKey: AppPreferences.canvasReverseZoomKey)
        defaults.set(LongStitchPanKey.option.rawValue, forKey: AppPreferences.gridPanKeyKey)
        preferences.settings.spacing = 37
        preferences.settings.zoomSensitivity = 1.25
        preferences.settings.exportPixels = "2110"
        let original = read()
        var draft = original
        draft.recommend(.trackpad)
        try check(draft.recommendedDevice == .trackpad, "Selecting trackpad changes the recommendation")
        for tool in AppWorkspace.allCases {
            try check(draft[tool].input.panMode == .keyboard && draft[tool].input.panKey == .space,
                      "Trackpad enables Space and drag for \(tool)")
            try check(draft[tool].actions.contains("空格") && !draft[tool].actions.contains("右键拖动"),
                      "Hints describe the chosen control for \(tool)")
            try check(draft[tool].output == original[tool].output, "Selecting a device preserves \(tool) export")
        }
        try check(draft[.freeCanvas].input.reverseZoom && draft[.freeCanvas].input.zoomSensitivity == 1.35 &&
                  draft[.longStitch].input.zoomSensitivity == 1.25, "Keep fine adjustments when selecting a preset")
        try check(read() == original, "Editing a draft does not change preferences")
        draft.fixedFolder = output.path
        draft[.longStitch].output.pixels = "3000"
        draft.restoreControls(from: original)
        try check(draft[.gridCollage].input == original[.gridCollage].input && draft[.longStitch].output.pixels == "3000" &&
                  draft.fixedFolder == output.path, "Using existing controls leaves draft exports intact")
        draft.recommend(.trackpad)
        draft[.gridCollage].input.panKey = .command
        draft[.freeCanvas].input.wheelBehavior = .pan
        draft[.freeCanvas].input.gestureBehavior = .zoom
        draft[.freeCanvas].placement = .cover
        draft[.longStitch].input.wheelBehavior = .pan
        draft[.longStitch].input.gestureBehavior = .zoom
        draft[.longStitch].input.reverseZoom = true
        draft[.longStitch].input.zoomSensitivity = 1.7
        draft[.freeCanvas].output.png = false
        draft[.gridCollage].output.edge = .long
        try check(draft.recommendedDevice == nil && draft[.gridCollage].actions.contains("Command") &&
                  draft[.freeCanvas].actions.contains("双指滚动缩放") && draft[.longStitch].actions.contains("双指滚动缩放") &&
                  draft[.longStitch].actions.contains("滚轮平移") && !draft[.longStitch].actions.contains("Option"),
                  "A mixed setup describes its actual keys and independent gestures")
        try check(draft[.freeCanvas].additionalChoices.contains("铺满画布") &&
                  draft[.freeCanvas].additionalChoices.contains("反转") &&
                  draft[.longStitch].additionalChoices.contains("1.70"),
                  "The confirmation includes the advanced choices")
        for tool in AppWorkspace.allCases {
            var bad = draft
            bad[tool].output.pixels = ""
            do {
                try bad.save(from: original, defaults: defaults, preferences: preferences)
                try check(false, "An invalid \(tool) export was accepted")
            } catch GuideSaveError.invalidExport(let workspace, _) {
                try check(workspace == tool && read() == original, "Validate every output before saving any controls")
            }
        }
        var bad = draft
        bad.fixedFolder = root.appendingPathComponent("offline").path
        do {
            try bad.save(from: original, defaults: defaults, preferences: preferences)
            try check(false, "Missing folder was accepted")
        } catch GuideSaveError.unavailableFolder {
            try check(read() == original, "Unavailable folder cannot partially apply choices")
        }

        preferences.settings.direction = .horizontal
        preferences.settings.left.isEnabled = true
        preferences.settings.left.size = 124
        // A missing ID is intentionally removed when the on-disk library is reopened.
        let mark = root.appendingPathComponent("mark.png")
        let ctx = CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: mark)
        let watermark = try library.importImage(from: mark, name: "测试", note: "").id
        preferences.selectWatermark(watermark, for: .top)
        defaults.set(2.25, forKey: AppPreferences.canvasZoomSensitivityKey)
        defaults.set("3650", forKey: AppPreferences.gridCollageExportPixelsKey)
        try draft.save(from: original, defaults: defaults, preferences: preferences)
        try preferences.flushSettings()
        let reopened = LongStitchPreferences(defaults: defaults, library: library)
        let saved = GuideSetup(defaults: defaults, long: reopened.settings)
        try check(saved.device == .trackpad && saved[.gridCollage].input.panKey == .command &&
                  saved[.freeCanvas].placement == .cover, "Device, per-tool keys and paper fit survive reopening")
        try check(saved[.freeCanvas].input.wheelBehavior == .pan && saved[.freeCanvas].input.gestureBehavior == .zoom &&
                  saved[.freeCanvas].input.hint.contains("双指滚动缩放"), "Real canvas preferences and hints agree")
        try check(saved[.freeCanvas].input.zoomSensitivity == 2.25 && saved[.gridCollage].output.pixels == "3650" &&
                  saved[.gridCollage].output.edge == .long, "Independent concurrent changes merge by field")
        try check(reopened.settings.spacing == 37 && reopened.settings.direction == .horizontal &&
                  reopened.settings.left.isEnabled && reopened.settings.left.size == 124 &&
                  reopened.settings.top.watermarkID == watermark, "Applying setup preserves long-stitch layout and watermark")
        try check(reopened.settings.panMode == .keyboard && reopened.settings.wheelBehavior == .pan &&
                  reopened.settings.gestureBehavior == .zoom && reopened.settings.reverseZoom &&
                  reopened.settings.zoomSensitivity == 1.7 &&
                  reopened.settings.exportPixels == "3000", "Long stitch reads the chosen controls and output")
        try check(reopened.settings.interaction.hint == "滚轮平移 · 双指滚动缩放 · 空格 + 左键拖动平移" &&
                  saved[.longStitch].actions == "空格 + 左键拖动画布，滚轮平移，按住右键滚动可缩放，双指滚动缩放，捏合缩放。" &&
                  saved[.longStitch].additionalChoices.contains("反转滚动缩放方向") &&
                  !saved[.freeCanvas].actions.contains("按住右键滚动"),
                  "Reopening retains the live shortcut, independent wheel modes and active zoom input")
        try check(AppPreferences.exportFolder(in: defaults) == output &&
                  defaults.string(forKey: AppPreferences.lastExportFolderKey) == root.path, "Keep successful export history")
        try check(!defaults.bool(forKey: AppPreferences.guideEnabledKey) && defaults.integer(forKey: AppPreferences.guideSeenKey) == 7 &&
                  defaults.bool(forKey: AppPreferences.skipGroupingPromptKey), "Manual setup is independent of tips and grouping")

        var single = saved
        single[.freeCanvas].recommend(.mouse)
        try single.save(from: saved, defaults: defaults, preferences: preferences)
        let changed = read()
        try check(changed[.longStitch] == saved[.longStitch] && changed[.gridCollage] == saved[.gridCollage] &&
                  changed[.freeCanvas].recommendedDevice == .mouse, "A single tool never changes other tools")
        var competing = changed
        competing[.longStitch].output.pixels = "2222"
        competing.fixedFolder = ""
        competing[.gridCollage].input.panKey = .control
        preferences.settings.exportPixels = "3333"
        do {
            try competing.save(from: changed, defaults: defaults, preferences: preferences)
            try check(false, "A concurrent export change was silently overwritten")
        } catch GuideSaveError.conflict {
            try check(read().fixedFolder == output.path && read()[.gridCollage].input.panKey == .command &&
                      preferences.settings.exportPixels == "3333", "Conflict leaves the entire draft unapplied")
        }
        try competing.save(from: changed, defaults: defaults, preferences: preferences, replacingConflicts: true)
        try check(preferences.settings.exportPixels == "2222" && read()[.gridCollage].input.panKey == .control &&
                  AppPreferences.exportFolder(in: defaults) == root, "Explicit overwrite and follow-last destination apply")
        let prior = read()
        var restored = prior
        restored.recommend(.trackpad)
        restored.recommend(.mouse)
        try restored.save(from: prior, defaults: defaults, preferences: preferences)
        try check(read()[.gridCollage].input.panKey == .control && read()[.gridCollage].input.panMode == .rightMouse,
                  "Choosing the mouse keeps the previously stored inactive keyboard shortcut")
        let mouse = read()
        try check(mouse[.longStitch].input.wheelBehavior == .pan &&
                  mouse[.freeCanvas].input.wheelBehavior == .zoom && mouse.recommendedDevice == .mouse,
                  "Applying mouse recommendations preserves each workspace's wheel behavior")
        var proposed = mouse
        proposed[.gridCollage].recommend(.trackpad)
        defaults.set(DragPanMode.keyboard.rawValue, forKey: AppPreferences.gridPanModeKey)
        do {
            try proposed.save(from: mouse, defaults: defaults, preferences: preferences)
            try check(false, "Competing shortcuts should require an explicit choice")
        } catch GuideSaveError.conflict {
            try check(read()[.gridCollage].input.panKey == .control, "A competing shortcut survives until confirmed")
        }
        AppPreferences.restoreGuidanceDefaults(in: defaults)
        try check(defaults.object(forKey: AppPreferences.guideDeviceKey) == nil, "Reset clears the stored device")

        let wheel = EditorScroll(horizontal: 0, vertical: 1, precise: false, continuous: false)
        let gesture = EditorScroll(horizontal: 7, vertical: 10, precise: true, continuous: true)
        let touchMouse = EditorScroll(horizontal: 0, vertical: 10, precise: true, continuous: false)
        var input = CanvasInteractionSettings()
        try check(wheel.canvasZoom(input)! > 1 && gesture.canvasZoom(input) == nil &&
                  touchMouse.canvasZoom(input)! > 1, "Two-finger gestures are separate from ordinary and touch mice")
        input.reverseZoom = true
        try check(wheel.canvasZoom(input)! < 1, "Reverse zoom is respected")
        input.wheelBehavior = .pan
        input.gestureBehavior = .zoom
        try check(wheel.canvasZoom(input) == nil && gesture.canvasZoom(input)! < 1 &&
                  gesture.panDelta == CGPoint(x: 7, y: 10), "Custom wheel and gesture behavior use different paths")
        for (json, expected) in [("{}", CanvasScrollBehavior.pan), (#"{"wheelMode":"zoom"}"#, .zoom),
                                 (#"{"wheelMode":"pan"}"#, .pan), (#"{"wheelMode":"invalid"}"#, .pan)] {
            let decoded = try JSONDecoder().decode(LongStitchSettings.self, from: Data(json.utf8))
            try check(decoded.wheelBehavior == expected, "Use the new default only when no valid wheel mode was stored")
        }
        let oldJSON = #"{"wheelMode":"scroll","zoomModifier":"command","panMode":"keyboard","panKey":"option","spacing":43,"zoomSensitivity":1.55}"#
        var long = try JSONDecoder().decode(LongStitchSettings.self, from: Data(oldJSON.utf8))
        try check(long.wheelBehavior == .pan && long.gestureBehavior == .pan && !long.reverseZoom &&
                  long.zoomSensitivity == 1.55 && long.panKey == .option && long.spacing == 43,
                  "Legacy wheel, drag, sensitivity and spacing survive retirement of the zoom modifier")
        let signature = ProjectCompositionSignature.longStitch([], settings: long)
        for wheelMode in CanvasScrollBehavior.allCases {
            for gestureMode in CanvasScrollBehavior.allCases {
                for reversed in [false,true] {
                    long.wheelBehavior = wheelMode
                    long.gestureBehavior = gestureMode
                    long.reverseZoom = reversed
                    long.zoomSensitivity = 2.8
                    let roundTrip = try JSONDecoder().decode(LongStitchSettings.self, from: JSONEncoder().encode(long))
                    let live = roundTrip.sanitized().interaction
                    let practice = GuideTool(.longStitch, defaults: defaults, long: long)
                    try check(practice.actions.contains("按住右键滚动") == (wheelMode == .pan)
                              && live.stitchWheelHint.contains("右键 + 滚轮") == (wheelMode == .pan)
                              && practice.additionalChoices.contains("2.80×"),
                              "Zoom remains available for a stitch even when both scroll modes pan")
                    try check(live == practice.input && live.zoomSensitivity == 2.8 &&
                              live.hint.contains(wheelMode == .zoom ? "滚轮缩放" : "滚轮平移") &&
                              live.hint.contains(gestureMode == .zoom ? "双指滚动缩放" : "双指滚动平移"),
                              "The editor, guide and live tooltip agree after reopening")
                    for (event, mode) in [(wheel,wheelMode), (touchMouse,wheelMode), (gesture,gestureMode)] {
                        let zoom = event.canvasZoom(live)
                        try check(mode == .pan ? zoom == nil : (zoom.map { reversed ? $0 < 1 : $0 > 1 } == true),
                                  "Mouse, precise wheel and gesture each obey the selected mode")
                    }
                    try check(ProjectCompositionSignature.longStitch([], settings: long) == signature,
                              "Changing navigation never marks an export dirty")
                }
            }
        }
        long.restoreInteractionDefaults()
        try check(long.interaction == CanvasInteractionSettings(wheelBehavior: .pan) && long.spacing == 43,
                  "Restore just navigation without changing margins or spacing")
        for key in LongStitchPanKey.allCases {
            long.panKey = key
            long.panMode = .keyboard
            let guide = GuideTool(.longStitch, defaults: defaults, long: long)
            try check(guide.actions.contains(key.title + " + 左键") &&
                      long.interaction.hint.contains(key.title + " + 左键") &&
                      !guide.actions.contains("右键拖动") && guide.actions.contains("按住右键滚动可缩放") &&
                      !long.interaction.hint.contains("右键拖动"),
                      "Keyboard replaces right drag, while the wheel shortcut stays available")
            long.panMode = .rightMouse
            let mouse = GuideTool(.longStitch, defaults: defaults, long: long)
            try check(mouse.actions.contains("右键") && !mouse.actions.contains(key.title) &&
                      long.interaction.hint == "滚轮平移 · 双指滚动平移 · 右键拖动平移",
                      "The inactive key is not shown in any right-drag hint")
        }
        try check(wheel.stitchPanDelta(for: .horizontal) == CGPoint(x: 10,y: 0) &&
                  wheel.stitchPanDelta(for: .vertical) == CGPoint(x: 0,y: 10) &&
                  gesture.stitchPanDelta(for: .horizontal) == gesture.panDelta,
                  "Wheel follows stitching axis and trackpad keeps both axes")

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 550))
        scrollView.contentView = LongStitchClipView()
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.001
        scrollView.maxMagnification = 4
        let doc = LongStitchDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 3200))
        scrollView.documentView = doc
        let mid = CGPoint(x: doc.bounds.midX, y: doc.bounds.midY)
        let clip = scrollView.contentView
        for scale in [0.15, 0.5, 1.6] as [CGFloat] {
            LongStitchViewportNavigation.setScale(scale, in: scrollView, anchor: mid)
            let origin = clip.bounds.origin
            try check(abs(clip.bounds.midX - mid.x) < 0.01 && abs(clip.bounds.midY - mid.y) < 0.01,
                      "Fit centers the image even after a drag")
            let start = clip.convert(mid, to: nil)
            let end = CGPoint(x:start.x+60, y:start.y-60)
            LongStitchViewportNavigation.drag(from: start, to: end, origin: origin, in: scrollView)
            try check(abs((origin.x - clip.bounds.minX) * scale - 60) < 0.01 &&
                      abs((origin.y - clip.bounds.minY) * scale - 60) < 0.01,
                      "Dragging moves both axes by 60 screen points at every scale")
            LongStitchViewportNavigation.pan(by: CGPoint(x: -60, y: -60), in: scrollView)
            try check(abs(origin.x - clip.bounds.minX) < 0.01 && abs(origin.y - clip.bounds.minY) < 0.01,
                      "Wheel pan and drag use screen coordinates")
            let anchor = CGPoint(x: start.x+28, y: start.y-40)
            let before = doc.convert(anchor, from:nil)
            LongStitchViewportNavigation.zoom(1.25, in: scrollView, atWindowPoint: anchor)
            let after = doc.convert(anchor, from:nil)
            try check(hypot(before.x-after.x,before.y-after.y) < 0.01, "Zoom stays under the mouse")
            LongStitchViewportNavigation.pan(by: CGPoint(x: 8000, y: -8000), in: scrollView)
            try check(clip.bounds.intersects(doc.frame), "Long drags leave the image reachable")
        }
        try check(wheel.gridZoom > 1 && gesture.gridZoom > 1, "Grid zoom supports both kinds of scrolling")

        let window = PracticeWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 190), styleMask: [.borderless],
                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let before = read()
        for workspace in AppWorkspace.allCases {
            var messages: [String] = []
            let view = GuidePracticeSurface(tool: initial[workspace]) { messages.append($0) }
            window.contentView = view
            func event(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            let start = CGPoint(x: 78, y: 65), end = CGPoint(x: 88, y: 75)
            view.rightMouseDown(with: event(.rightMouseDown, start))
            if workspace != .gridCollage {
                view.rightMouseDragged(with: event(.rightMouseDragged, CGPoint(x: 80, y: 67)))
                try check(view.pan == .zero && messages.isEmpty, "Pointer jitter does not move the practice canvas")
            }
            view.rightMouseDragged(with: event(.rightMouseDragged, end))
            view.rightMouseUp(with: event(.rightMouseUp, end))
            try check((workspace == .gridCollage ? view.offsets[0] : view.pan) == CGPoint(x: 10, y: 10) &&
                      !messages.isEmpty, "Right-drag in \(workspace) gives immediate feedback")
            view.tool.input.panMode = .keyboard
            view.tool.input.panKey = .option
            view.mouseDown(with: event(.leftMouseDown, end, .option))
            view.mouseDragged(with: event(.leftMouseDragged, start, .option))
            view.mouseUp(with: event(.leftMouseUp, start, .option))
            try check((workspace == .gridCollage ? view.offsets[0] : view.pan) == .zero,
                      "A keyboard drag in \(workspace) uses the selected modifier")
            let other = CGPoint(x: 169, y: 132)
            view.mouseDown(with: event(.leftMouseDown, start))
            view.mouseDragged(with: event(.leftMouseDragged, other))
            view.mouseUp(with: event(.leftMouseUp, other))
            try check(workspace == .freeCanvas ? view.offsets[0] != .zero && view.pan == .zero : view.reversed,
                      "Plain left drag keeps its own meaning in \(workspace)")
            view.tool.recommend(.trackpad)
            func space(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: " ",
                                 charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
            }
            window.pointer = CGPoint(x: -10, y: -10)
            try check(view.handlePanKey(space(.keyDown)) != nil, "Space outside the example remains available")
            window.pointer = view.convert(start, to: nil)
            try check(view.handlePanKey(space(.keyDown, modifiers: .command)) != nil,
                      "Do not consume Command-Space")
            try check(view.handlePanKey(space(.keyDown)) == nil, "Space over the example arms a keyboard drag")
            view.mouseDown(with: event(.leftMouseDown, start))
            view.mouseDragged(with: event(.leftMouseDragged, end))
            try check((workspace == .gridCollage ? view.offsets[0] : view.pan) == CGPoint(x: 10, y: 10),
                      "Space plus left drag uses the recommended action in \(workspace)")
            try check(view.handlePanKey(space(.keyUp)) == nil, "Release finishes the Space gesture")
            view.mouseDragged(with: event(.leftMouseDragged, other))
            view.mouseUp(with: event(.leftMouseUp, other))
            try check((workspace == .gridCollage ? view.offsets[0] : view.pan) == CGPoint(x: 10, y: 10),
                      "Releasing Space stops panning immediately without swapping")
            if workspace == .longStitch {
                view.tool.input.wheelBehavior = .pan
                let point = view.convert(start, to: nil)
                let tick = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                    wheel1: 1, wheel2: 0, wheel3: 0)!)!
                for mode in [DragPanMode.keyboard, .rightMouse] {
                    view.tool.input.panMode = mode
                    view.rightMouseDown(with: event(.rightMouseDown, start))
                    view.scrollWheel(with: tick)
                    let scaled = view.zoom, after = view.pan
                    view.rightMouseDragged(with: event(.rightMouseDragged, other))
                    try check(scaled != 1 && view.pan == after, "Right-wheel zoom cannot accidentally drag the sample")
                    view.rightMouseUp(with: event(.rightMouseUp, start))
                    view.scrollWheel(with: tick)
                    try check(view.zoom == scaled && view.pan != after, "Practice resumes wheel panning on release")
                    let fit = NSEvent.keyEvent(with: .keyDown, location: point, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: "q",
                        charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
                    try check(view.handlePanKey(fit) == nil && view.zoom == 1 && view.pan == .zero,
                              "Q fits the sample for both input modes")
                }
            }
            view.disconnect()
        }
        try check(read() == before, "Practicing cannot change editor settings")
        try preferences.flushSettings()
        return checks
    }
}
