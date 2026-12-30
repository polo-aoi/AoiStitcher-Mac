import AppKit
import SwiftUI

/// Render the actual settings pages in an undisplayed test window. The optional
/// preview directory is useful for visual checks of spacing, appearance and text.
@MainActor enum SettingsPresentationRegressionTests {
    static func run() async throws -> Int {
        _ = NSApplication.shared
        let domain = "AoiStitcher-layout-\(UUID().uuidString)"
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        let defaults = UserDefaults(suiteName: domain)!
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? manager.removeItem(at: root)
        }
        let projects = LibraryLocation.projects.destination(under: root)
        try manager.createDirectory(at: projects, withIntermediateDirectories: true)
        let papers = PaperLibraryStore(directory: LibraryLocation.papers.destination(under: root), trashOnDelete: false)
        let watermarks = WatermarkLibraryStore(directoryURL: LibraryLocation.watermarks.destination(under: root))
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        let preferences = LongStitchPreferences(defaults: defaults, library: watermarks)
        let previewFolder = ProcessInfo.processInfo.environment["AOISTITCHER_SETTINGS_PREVIEWS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let previewFolder { try manager.createDirectory(at: previewFolder, withIntermediateDirectories: true) }
        let scenarios: [(String, AppSettingsPage, AppWorkspace, Int)] = [
            ("general", .general, .gridCollage, 1), ("general-dark", .general, .gridCollage, 2),
            ("export", .export, .gridCollage, 1), ("export-long", .export, .longStitch, 2),
            ("controls-grid", .controls, .gridCollage, 1), ("controls-free", .controls, .freeCanvas, 1),
            ("controls-long", .controls, .longStitch, 2), ("controls-long-light", .controls, .longStitch, 1),
            ("storage", .storage, .gridCollage, 1), ("storage-dark", .storage, .gridCollage, 2),
            ("storage-memory", .storage, .gridCollage, 1), ("storage-moved", .storage, .gridCollage, 1)
        ]
        for (name, page, tool, theme) in scenarios {
            defaults.set(theme, forKey: "colorSchemeStyle")
            if name == "storage-moved" {
                let remote = root.appendingPathComponent("Pictures/AoiStitcher Assets")
                for folder in ["Papers", "Watermarks"] {
                    try manager.createDirectory(at: remote.appendingPathComponent(folder), withIntermediateDirectories: true)
                }
                papers.activate(remote)
                watermarks.activate(remote)
                defaults.set(512, forKey: PreviewCache.limitKey)
            }
            if name == "storage-memory" { defaults.set(0, forKey: PreviewCache.limitKey) }
            let view = AppSettingsView(activeProjectRoot: projects, defaults: defaults,
                                       preferences: preferences, papers: papers, initialPage: page, initialWorkspace: tool)
                .buttonStyle(.appSecondary).textFieldStyle(.appRoundedBorder).tint(AppPalette.accent)
                .defaultAppStorage(defaults)
                .environment(\.colorScheme, theme == 2 ? .dark : .light)
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            guard size.width >= 650, size.width <= 800, size.height >= 480, size.height <= 640 else {
                throw NSError(domain: "SettingsPresentation", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid settings window dimensions for \(name): \(size)"])
            }
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: theme == 2 ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            if let previewFolder {
                try await Task.sleep(for: .milliseconds(120))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                let rect = host.bounds
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else {
                    throw NSError(domain: "SettingsPresentation", code: 2)
                }
                host.cacheDisplay(in: rect, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else {
                    throw NSError(domain: "SettingsPresentation", code: 3)
                }
                try data.write(to: previewFolder.appendingPathComponent(name + ".png"), options: .atomic)
            }
        }
        var draft = GuideSetup(defaults: defaults, long: preferences.settings)
        draft.recommend(.trackpad)
        draft[.longStitch].input.wheelBehavior = .pan
        draft[.longStitch].input.gestureBehavior = .zoom
        for tool in AppWorkspace.allCases { draft[tool].input.panKey = .command }
        for tip in FirstUseTip.allCases {
            let actions = tip.workspace.map { draft[$0].actions } ?? ""
            let card = FirstUseCard(tip: tip, actions: actions, setup: {}, dismiss: {}, skip: {})
                .tint(AppPalette.accent).defaultAppStorage(defaults)
            let size = NSHostingView(rootView: card).fittingSize
            // Leave the two home drop targets and the editor export controls usable
            // at the minimum window size (1020 × 740).
            let maximumWidth: CGFloat = tip.workspace == nil ? 480 : EditorStyle.sidebarWidth
            guard (240...maximumWidth).contains(size.width), (120...274).contains(size.height) else {
                throw NSError(domain: "SettingsPresentation", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "First-use tip \(tip) exceeds its available space: \(size)"])
            }
        }
        let entries: [AppWorkspace?] = [nil] + AppWorkspace.allCases
        for tool in entries {
            let view = GuideSetupView(workspace: tool, defaults: defaults, preferences: preferences)
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            guard (580...680).contains(size.width), (450...550).contains(size.height) else {
                throw NSError(domain: "SettingsPresentation", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "Setup should fit the Settings window: \(size)"])
            }
        }
        return scenarios.count + FirstUseTip.allCases.count + entries.count
    }
}
