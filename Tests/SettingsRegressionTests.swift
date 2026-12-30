import AppKit
import SwiftUI

@MainActor enum SettingsRegressionTests {
    private final class WindowDelegate: NSObject, NSWindowDelegate {
        var closeCount = 0
        var resizeCount = 0
        var allowClose = true
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            closeCount += 1
            return allowClose
        }
        func windowDidResize(_ notification: Notification) { resizeCount += 1 }
    }

    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "SettingsRegressionTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }
        let domain = "AoiStitcher-settings-\(UUID().uuidString)"
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            try? manager.removeItem(at: base)
            defaults.removePersistentDomain(forName: domain)
        }
        try check(PreviewCache.defaultMB == 1000 && PreviewCache.choices == [0, 256, 512, 1000, 2000, 5000, 10000],
                  "New installations have a one GB budget and seven choices")
        defaults.set(512, forKey: PreviewCache.limitKey)
        try check(ProjectThumbnailResolution.display(pixelSize: 480) == .browsing768 &&
                  ProjectThumbnailResolution.display(pixelSize: 700) == .browsing1024 &&
                  ProjectThumbnailResolution.display(pixelSize: 960) == .detail1080,
                  "High density boards request intermediate detail as needed")
        let active = LibraryLocation.projects.destination(under: base)
        let paperRoot = LibraryLocation.papers.destination(under: base)
        let alternate = base.appendingPathComponent("新位置", isDirectory: true)
        try manager.createDirectory(at: active, withIntermediateDirectories: true)
        try manager.createDirectory(at: alternate, withIntermediateDirectories: true)
        let papers = PaperLibraryStore(directory: paperRoot, trashOnDelete: false)
        let watermarks = WatermarkLibraryStore(directoryURL: base.appendingPathComponent("watermarks"))
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        let longDefaults = ExportDraft.standard(for: .longStitch)
        try check(longDefaults.pixels == "1440" && longDefaults.edge == .short && longDefaults.png,
                  "Long-stitch export defaults to a 1440 px short edge and PNG")
        let damaged = LongStitchSettings(spacing: 41, exportPixels: "")
        defaults.set(try JSONEncoder().encode(damaged), forKey: LongStitchPreferences.settingsKey)
        let preferences = LongStitchPreferences(defaults: defaults, library: watermarks)
        try check(preferences.settings.exportPixels == "1440" && preferences.settings.spacing == 41,
                  "An invalid long-stitch pixel value is recovered without resetting layout")
        try check(AppPalette.preferredScheme(0) == nil && AppPalette.preferredScheme(1) == .light
                  && AppPalette.preferredScheme(2) == .dark && AppPalette.preferredScheme(-2) == .light,
                  "System, existing light and dark preferences all resolve correctly")
        defaults.set("", forKey: "exportWidth")
        defaults.set("bad", forKey: AppPreferences.gridCollageExportPixelsKey)
        try check(ExportDraft.load(.freeCanvas, in: defaults).pixels == "2560"
                  && ExportDraft.load(.gridCollage, in: defaults).pixels == "3000",
                  "Old uncommitted empty and non-numeric text cannot block exports")
        for tool in AppWorkspace.allCases {
            var draft = ExportDraft.standard(for: tool)
            try check(draft.validate().error == nil, "Every default can be saved")
            draft.edge = .long
            draft.pixels = " 03500 "
            draft.png.toggle()
            if tool == .longStitch { preferences.settings.spacing = 79 }
            try check(draft.save(in: defaults, preferences: preferences), "A complete valid draft saves for \(tool.title)")
            let stored = ExportDraft.load(tool, in: defaults, longSettings: preferences.settings)
            try check(stored.pixels == "3500" && stored.edge == .long && stored.png == draft.png,
                      "Valid text is normalized, and the format and edge survive")
            for value in ["", "-1", "1.2", "16385", "text"] {
                var invalid = draft
                invalid.pixels = value
                invalid.png.toggle()
                try check(!invalid.save(in: defaults, preferences: preferences)
                          && ExportDraft.load(tool, in: defaults, longSettings: preferences.settings) == stored,
                          "An invalid value never changes the saved pixels, edge, or format")
            }
            draft.pixels = "1"
            try check((draft.validate().error == nil) == (tool == .longStitch),
                      "Only long stitching allows fewer than 200 pixels")
            draft.edge = .short
            draft.pixels = "8001"
            try check(!draft.save(in: defaults, preferences: preferences), "Impossible minimum area is rejected")
            draft.pixels = "4000"
            try check(!draft.save(in: defaults, preferences: preferences,
                                  logicalSize: CGSize(width: 10, height: 1), aspects: [0.1, 0.1]),
                      "The current composition, including long photo margins, must fit the renderer limits")
        }
        var editor = ExportEditingState(.standard(for: .gridCollage))
        editor.draft.pixels = "42"
        var otherWindow = editor.stored
        otherWindow.png.toggle()
        editor.receive(otherWindow)
        try check(editor.draft.pixels == "42" && editor.draft.png == otherWindow.png
                  && !editor.hasConflict && editor.changed,
                  "A format change in another window preserves an incomplete size entry")
        editor.draft.pixels = "4200"
        otherWindow.pixels = "3600"
        editor.receive(otherWindow)
        try check(editor.hasConflict && editor.draft.pixels == "4200" && editor.stored.pixels == "3600",
                  "Conflicting size edits stay separate until the user chooses")
        otherWindow.edge = .long
        editor.receive(otherWindow)
        try check(editor.hasConflict && editor.draft.edge == .long, "An unrelated update cannot hide a conflict")
        editor.draft.pixels = otherWindow.pixels
        try check(!editor.changed && !editor.hasConflict, "Matching the latest size resolves the conflict")
        otherWindow.pixels = "3800"
        editor.receive(otherWindow)
        try check(!editor.changed && editor.draft == otherWindow, "An untouched form follows the other window")
        try preferences.flushSettings()
        let reopened = LongStitchPreferences(defaults: defaults, library: watermarks)
        try check(reopened.settings.spacing == 79 && reopened.settings.exportPixels == "3500"
                  && reopened.settings.exportEdge == .long && !reopened.settings.exportPNG,
                  "Saving an export draft merges with the latest long-stitch layout and survives reopening")
        try check(ExportDraft.load(.gridCollage, in: defaults).png && !ExportDraft.load(.freeCanvas, in: defaults).png,
                  "The three output formats do not share a key")

        defaults.set(alternate.path, forKey: AppPreferences.lastExportFolderKey)
        try check(AppPreferences.exportFolder(in: defaults) == alternate, "All export panels follow the last successful folder")
        defaults.set(base.path, forKey: AppPreferences.fixedExportFolderKey)
        try check(AppPreferences.exportFolder(in: defaults) == base, "A fixed destination takes priority")
        defaults.set(alternate.appendingPathComponent("offline").path, forKey: AppPreferences.fixedExportFolderKey)
        try check(AppPreferences.exportFolder(in: defaults) == alternate, "An unavailable disk falls back without losing the preference")
        defaults.set(base.path, forKey: AppPreferences.fixedExportFolderKey)
        for key in [AppPreferences.projectRootKey, WatermarkLocation.key, PaperLibraryLocation.preferenceKey] {
            defaults.set(alternate.path, forKey: key)
        }
        try check(active.lastPathComponent == "Projects" && papers.directory.lastPathComponent == "Papers"
                  && LibraryLocation.watermarks.destination(under: base).lastPathComponent == "Watermarks",
                  "All managed directories have stable English names")
        for kind in LibraryLocation.allCases {
            let fixed = kind.destination(under: LibraryEnvironment.libraryParent)
            try check([AppPreferences.projectRootURL(), PaperLibraryLocation.defaultRoot, WatermarkLocation.directory].contains(fixed)
                      && fixed.path.contains("/Library/Application Support/AoiStitcher/"), "Fixed per-user libraries")
        }
        try check(LibraryEnvironment.previewCache.path.hasSuffix("/Library/Caches/AoiStitcher/Previews"), "Disposable cache is separate")
        defaults.set("/not-a-real-export", forKey: "lastExportDir")
        AppPreferences.restoreDefaults(in: defaults)
        try check(defaults.object(forKey: "lastExportDir") == nil && AppPreferences.exportFolder(in: defaults) == base,
                  "Reset preserves explicit export folder and clears recent destinations")
        try check(defaults.integer(forKey: PreviewCache.limitKey) == 512, "Previous explicit budget survives reset")
        let file = base.appendingPathComponent("existing-file")
        try Data([9]).write(to: file)

        let images = try [1800, 36, 250].map { width -> URL in
            let url = base.appendingPathComponent("source-\(width).png")
            let context = CGContext(data: nil, width: width, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
            return url
        }
        let good = LongStitchImageBatch(images)
        try check(good.items().map(\.url) == images && good.images.map { Int($0.size.width) } == [1800, 36, 250] && good.images[0].image.width <= 768,
                  "Batch loading keeps the supplied order and original geometry using bounded previews")
        let protectedBytes = try Data(contentsOf: images[0])
        var preventedReplacement = false
        do { try ExportFileSafety.write(Data([1, 2, 3]), to: images[0], protecting: good.items().map(\.url)) }
        catch ExportFileError.protectedSource { preventedReplacement = true }
        let afterProtection = try Data(contentsOf: images[0])
        try check(preventedReplacement && protectedBytes == afterProtection, "Long-stitch output cannot replace an input photo")
        let broken = LongStitchImageBatch([images[0], file, images[1]])
        try check(broken.images.isEmpty && broken.failureMessage?.contains(file.lastPathComponent) == true,
                  "A bad image explains the failure and cannot partially replace the layout")

        let bridge = ProjectEditorBridge()
        let library = ProjectLibraryStore(projectsDirectory: active)
        func decision() -> WorkspaceExitState { WorkspaceExitState(library: library, bridge: bridge) }
        try check(decision() == .ready, "A clean idle workspace exits without a prompt")
        try check(!decision().allowsExit(save: { false }, confirm: { true }, showBusy: {}),
                  "A metadata write failure vetoes even a clean exit")
        try check(WorkspaceExitState(library: library, bridge: bridge, paperBusy: true) == .busy
                  && WorkspaceExitState(library: library, bridge: bridge, hasOpenDialog: true) == .busy,
                  "Relocating a library and open dialogs block exit")
        bridge.send(operation: .longStitch, urls: images)
        try check(decision() == .busy, "A pending import request blocks exit before the editor consumes it")
        bridge.consume(id: bridge.request!.id)
        for operation in ProjectOperation.allCases {
            bridge.update(operation: operation, count: 1, signature: "initial", isBusy: true)
            try check(decision() == .busy, "An importing editor blocks exit")
            bridge.update(operation: operation, count: 1, signature: "initial", isBusy: false)
            try check(decision() == .confirm && !decision().allowsExit(save: { true }, confirm: { false }, showBusy: {}),
                      "Cancelling keeps every unexported editor alive")
            try check(decision().allowsExit(save: { true }, confirm: { true }, showBusy: {}),
                      "An explicit discard can finish the exit")
            bridge.beginExport()
            try check(decision() == .busy, "An export blocks a destructive exit")
            bridge.didExport(operation: operation, signature: "initial")
            bridge.endExport()
            try check(decision() == .ready, "A successfully exported layout allows exit")
        }
        let temporary = ProjectLibraryStore(temporarySession: true)
        temporary.importURLs([images[1]])
        for _ in 0..<200 where temporary.isImporting { try await Task.sleep(for: .milliseconds(10)) }
        try check(WorkspaceExitState(library: temporary, bridge: bridge) == .confirm,
                  "Temporary materials alone require confirmation")

        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let original = WindowDelegate()
        window.delegate = original
        let anchor = WindowCloseGuard.Anchor()
        window.contentView = anchor
        try check(window.delegate === anchor.proxy && anchor.proxy.original === original,
                  "The main window installs one close guard without dropping its SwiftUI delegate")
        let initialResizes = original.resizeCount
        window.delegate?.windowDidResize?(Notification(name: NSWindow.didResizeNotification, object: window))
        try check(original.resizeCount == initialResizes + 1, "Unrelated window callbacks are forwarded")
        anchor.detach()
        try check(window.delegate === original, "The previous window delegate is restored on dismantle")
        let settings = WindowCloseGuard.Anchor()
        settings.role = .settings(hasDraft: false, discard: { preconditionFailure("No input to discard") })
        window.contentView = settings
        try check(ProjectLibraryLifecycle.settingsGuard === settings && ProjectLibraryLifecycle.mainWindow == nil,
                  "A settings window does not replace the guarded workspace")
        try check(settings.permitsQuit() && settings.proxy.windowShouldClose(window),
                  "Clean settings permit both close and quit without a confirmation")
        settings.detach()
        try check(ProjectLibraryLifecycle.settingsGuard == nil && window.delegate === original,
                  "Closing settings releases its guard and preserves the previous delegate")
        original.closeCount = 0
        var allowed = false
        let proxy = WindowCloseGuard.Delegate { allowed }
        proxy.original = original
        window.delegate = proxy
        try check(window.delegate?.windowShouldClose?(window) == false && original.closeCount == 0,
                  "Cancelling a close leaves the window and its delegate untouched")
        allowed = true
        original.allowClose = false
        try check(window.delegate?.windowShouldClose?(window) == false && original.closeCount == 1,
                  "The previous delegate can still veto an allowed close")
        original.allowClose = true
        try check(window.delegate?.windowShouldClose?(window) == true && original.closeCount == 2,
                  "The allowed close reaches the original delegate exactly once")
        window.delegate = nil
        return checks
    }
}
