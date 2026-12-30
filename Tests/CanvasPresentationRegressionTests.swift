import AppKit
import SwiftUI

@MainActor enum CanvasPresentationRegressionTests {
    static func run() throws -> Int {
        _ = NSApplication.shared
        let store = CanvasStore()
        let view = CanvasWorkspaceView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.store = store
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.synchronizeDocument()
        view.display()
        view.needsDisplay = false
        guard !view.needsDisplay else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The canvas did not settle before the focus check"])
        }

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        guard !view.needsDisplay else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "An idle canvas redrew when the export popover took focus"])
        }
        let existingPanels = NSApp.windows.filter { $0 is NSPanel }.count
        let buttons = NSHostingView(rootView: HStack {
            ForEach(0..<3) { index in
                EditorSettingsPanelButton(isEnabled: index == 0, contentRevision: "\(index)",
                                          panelSize: CGSize(width: 180, height: 80)) { dismiss in
                    Button("完成", action: dismiss).frame(width: 180, height: 80)
                }
                .frame(width: 26, height: 26)
            }
        })
        let buttonWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 180, height: 80),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        buttonWindow.isReleasedWhenClosed = false
        defer { buttonWindow.close() }
        buttonWindow.contentView = buttons
        buttons.layoutSubtreeIfNeeded()
        guard NSApp.windows.filter({ $0 is NSPanel }).count == existingPanels else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "Creating editor buttons eagerly created settings panels"])
        }

        var buttonClicks = 0
        let settingsButton = EditorSettingsPanelButton(isEnabled: true, contentRevision: "test",
                                                       panelSize: CGSize(width: 180, height: 80)) { dismiss in
            Button("完成") {
                buttonClicks += 1
                dismiss()
            }
                .frame(width: 180, height: 80)
        }
        let coordinator = settingsButton.makeCoordinator()
        let anchor = NSButton(frame: CGRect(x: 20, y: 20, width: 26, height: 26))
        window.contentView = anchor
        coordinator.togglePanel(anchor)
        let visiblePanels = NSApp.windows.filter { $0 is NSPanel && $0.isVisible }
        let panel = visiblePanels.first
        guard let panel, panel.canBecomeKey, panel.frame.width >= 180, panel.frame.height >= 80,
              panel.backgroundColor.alphaComponent == 0,
              panel.contentView?.layer?.cornerRadius == 10,
              panel.contentView?.hitTest(CGPoint(x: 90, y: 40)) != nil else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Export settings panel cannot receive input: visible=\(visiblePanels.count), key=\(panel?.isKeyWindow.description ?? "nil"), canBecomeKey=\(panel?.canBecomeKey.description ?? "nil"), frame=\(panel?.frame.debugDescription ?? "nil"), content=\(panel?.contentView?.frame.debugDescription ?? "nil")"])
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: 90, y: 40),
                                                 modifierFlags: [], timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw NSError(domain: "CanvasPresentationRegressionTests", code: 5)
            }
            panel.sendEvent(event)
        }
        guard buttonClicks == 1 else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "The settings button did not receive a click"])
        }
        coordinator.close()

        let domain = "aoistitcher.export-presentation." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let libraryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(domain, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: libraryDirectory) }
        let preferences = LongStitchPreferences(defaults: defaults,
            library: WatermarkLibraryStore(directoryURL: libraryDirectory))
        let freeHeight = NSHostingView(rootView:
            ExportSettingsView(workspace: .freeCanvas, defaults: defaults, preferences: preferences,
                               logicalSize: CGSize(width: 4, height: 3), onDone: {})
                .defaultAppStorage(defaults)).fittingSize.height
        let gridHeight = NSHostingView(rootView:
            ExportSettingsView(workspace: .gridCollage, defaults: defaults, preferences: preferences,
                               logicalSize: CGSize(width: 4, height: 3), onDone: {})
                .defaultAppStorage(defaults)).fittingSize.height
        let longHeight = NSHostingView(rootView:
            ExportSettingsView(workspace: .longStitch, defaults: defaults, preferences: preferences, aspects: [0.5, 0.5], onDone: {})
                .defaultAppStorage(defaults)).fittingSize.height
        guard freeHeight > 0, freeHeight < 310, 310 - freeHeight < 40,
              gridHeight > 0, gridHeight < 310, 310 - gridHeight < 40,
              longHeight > 0, longHeight < 340, 340 - longHeight < 50 else {
            throw NSError(domain: "CanvasPresentationRegressionTests", code: 8,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Export settings content is clipped: free=\(freeHeight), grid=\(gridHeight), long=\(longHeight)"])
        }
        return 7
    }
}
