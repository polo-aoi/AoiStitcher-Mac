import AppKit
import SwiftUI

/// Navigation checks use an undisplayed hosting view and temporary preferences.
/// No screen capture, user project, or interactive window session is involved.
@MainActor enum ProjectWindowNavigationRegressionTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "ProjectWindowNavigationRegressionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }

        _ = NSApplication.shared
        var homes = 0
        var settings = 0
        var chosen: [String] = []
        var navigation = ProjectWindowNavigation(
            selectedWorkspace: "library", workspaces: AppWorkspace.allCases,
            homeEnabled: true, onHome: { homes += 1 },
            onSelectWorkspace: { chosen.append($0) }, onSettings: { settings += 1 })

        // Exercise SwiftUI's actual toolbar, including the flexible space on Home.
        func inspect(_ navigation: ProjectWindowNavigation, width: CGFloat, dark: Bool) throws {
            let host = NSHostingController(rootView: Color.clear.projectNavigation(navigation))
            let window = NSWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.title = "AoiStitcher"
            window.toolbarStyle = .unifiedCompact
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setFrame(CGRect(x: 0, y: 0, width: width, height: 740), display: true)
            window.contentView?.superview?.layoutSubtreeIfNeeded()

            let height = window.frame.height - window.contentLayoutRect.maxY
            try check(!window.isVisible && window.isMovable && window.title == "AoiStitcher",
                      "The hidden test window retains its title and native dragging")
            try check(window.toolbar?.isVisible == true && height > 0 && height <= 52,
                      "The toolbar and title share one compact row")
            let controls = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            try check(controls.count == 3 && controls.allSatisfy { !$0.isHiddenOrHasHiddenAncestor },
                      "The real close, minimize and zoom buttons remain available")
            let lights = controls.map { $0.convert($0.bounds, to: nil) }.reduce(CGRect.null) { $0.union($1) }
            let items = (window.toolbar?.items ?? []).compactMap(\.view)
                .filter { !$0.isHiddenOrHasHiddenAncestor }
                .map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
            try check(items.count == (navigation.selectedWorkspace == nil ? 2 : 3),
                      "Home and settings always appear, and only active sessions show workspaces")
            let home = items[0], settings = items[items.count - 1]
            try check(home.minX > lights.maxX && home.maxX < 180 && settings.minX > width - 100 &&
                      settings.maxX <= width, "Home clears the window buttons and settings stays at the far right")
            try check(items.allSatisfy { abs($0.midY - lights.midY) <= 2 &&
                $0.minY >= window.contentLayoutRect.maxY && $0.maxY <= window.frame.height },
                "All navigation controls align with the window buttons and clear the editor")
            if navigation.selectedWorkspace != nil {
                let picker = items[1]
                try check(abs(picker.midX - width / 2) <= 1 && picker.width >= CGFloat(navigation.segments.count) * 116,
                          "At \(Int(width)) pt the labeled workspaces are centered against the whole window")
                try check(home.maxX + 20 < picker.minX && picker.maxX + 20 < settings.minX,
                          "There is room to drag the window on both sides of the picker")
            }
        }
        for width: CGFloat in [1020, 1280, 1920] {
            try inspect(navigation, width: width, dark: width == 1020)
        }
        var home = navigation
        home.selectedWorkspace = nil
        try inspect(home, width: 1020, dark: false)
        try inspect(home, width: 1280, dark: true)

        navigation.requestHome()
        navigation.onSettings()
        try check(homes == 1 && settings == 1, "Home and settings route to the supplied actions")
        for id in ["library"] + AppWorkspace.allCases.map(\.rawValue) {
            navigation.workspaceBinding.wrappedValue = id
            try check(chosen.last == id, "Workspace button binding routes \(id)")
            try check(navigation.workspaceBinding.wrappedValue == "library",
                      "A navigation request does not visually select an editor before its owner accepts")
        }

        let reordered: [AppWorkspace] = [.longStitch, .gridCollage, .freeCanvas]
        navigation.workspaces = reordered
        navigation.selectedWorkspace = "freeCanvas"
        try check(navigation.segments.map(\.value) == ["library", "longStitch", "gridCollage", "freeCanvas"] &&
                  navigation.segments[1].title == "长图拼接" && navigation.workspaceBinding.wrappedValue == "freeCanvas",
                  "Saved workspace order changes presentation without changing selection identity")
        navigation.workspaceBinding.wrappedValue = navigation.segments[1].value
        try check(chosen.last == "longStitch" && navigation.selectedWorkspace == "freeCanvas",
                  "Reordered controls route by identity and keep selection controlled by the owner")

        let previousChoices = chosen.count
        navigation.homeEnabled = false
        navigation.navigationEnabled = false
        navigation.requestHome()
        navigation.workspaceBinding.wrappedValue = "gridCollage"
        try check(homes == 1 && chosen.count == previousChoices,
                  "Busy or modal states block home and workspace callbacks")
        navigation.onSettings()
        try check(settings == 2, "Settings remains available as in the existing navigation behavior")

        navigation.homeEnabled = true
        navigation.navigationEnabled = true
        navigation.selectedWorkspace = nil
        navigation.workspaceBinding.wrappedValue = "gridCollage"
        try check(chosen.count == previousChoices,
                  "The homepage hides and rejects workspace selection until a session opens")
        navigation.selectedWorkspace = "gridCollage"
        navigation.showsProjectMaterials = false
        try check(navigation.segments.map(\.value) == reordered.map(\.rawValue),
                  "Direct editors can omit the project-material destination")
        navigation.requestWorkspace("library")
        navigation.requestWorkspace("compression")
        navigation.requestWorkspace("unknown")
        try check(chosen.count == previousChoices,
                  "Hidden, retired and unknown destinations cannot trigger navigation")

        navigation.showsProjectMaterials = true
        navigation.selectedWorkspace = "library"
        navigation.materialSelectionCount = 3
        try check(navigation.selectionHint.contains("3 张") && navigation.selectionHint.contains("定位") &&
                  !navigation.selectionHint.contains("拖入画布"),
                  "Workspace navigation describes revealing the selection without importing it")

        let ungrouped = ProjectMaterialGuidance(hasPhotos: true, hasMaterials: true, selectedCount: 2,
                                                inGroup: false, canCreate: true)
        let subset = ProjectMaterialGuidance(hasPhotos: true, hasMaterials: false, selectedCount: 2,
                                            inGroup: true, canCreate: true)
        let entire = ProjectMaterialGuidance(hasPhotos: true, hasMaterials: true, selectedCount: 2,
                                            inGroup: true, canCreate: false)
        try check(ungrouped == .materials(2) && ungrouped.offersQuickGroup,
                  "A material selection offers grouping before dragging")
        try check(subset == .groupMembers(2) && subset.offersQuickGroup,
                  "A subset can split even when there are no loose materials")
        try check(entire == .wholeGroup(2) && !entire.offersQuickGroup,
                  "A newly created or fully selected group never suggests Return")
        try check(ProjectMaterialGuidance(hasPhotos: false, hasMaterials: false, selectedCount: 0,
                                          inGroup: false, canCreate: false) == .empty &&
                  ProjectMaterialGuidance(hasPhotos: true, hasMaterials: true, selectedCount: 0,
                                          inGroup: false, canCreate: false) == .ready &&
                  ProjectMaterialGuidance(hasPhotos: true, hasMaterials: false, selectedCount: 0,
                                          inGroup: true, canCreate: false) == .allGrouped,
                  "Idle guidance distinguishes an empty project, available materials and completed groups")
        try check(!ProjectMaterialGuidance(hasPhotos: true, hasMaterials: true, selectedCount: 2,
                                           inGroup: false, canCreate: false).offersQuickGroup,
                  "Invalid material selections do not advertise an unavailable action")

        let materialNavigation = ProjectMaterialNavigation()
        let group = UUID()
        let first = UUID(), second = UUID()
        let examples: [ProjectMaterialNavigation.Selection] = [
            .init(), .init(ids: [first, second]), .init(ids: [first], groupID: group),
            .init(ids: [first, second], groupID: group, wholeGroup: true)
        ]
        for selection in examples {
            materialNavigation.selection = selection
            for workspace in reordered {
                let result = materialNavigation.selectWorkspace(workspace.rawValue, from: "library")
                try check(result == workspace.rawValue && materialNavigation.selection == selection,
                          "Navigation opens \(workspace.title) immediately and preserves the reveal target")
                try check(materialNavigation.selectWorkspace("library", from: result) == "library",
                          "Return to materials without changing the selected group")
            }
        }
        try check(materialNavigation.selectWorkspace("longStitch", from: "freeCanvas") == "longStitch",
                  "Editors can switch directly with a retained selection")
        for invalid in ["compression", "unknown"] {
            try check(materialNavigation.selectWorkspace(invalid, from: "library") == "library",
                      "Reject retired or unknown destinations")
        }
        materialNavigation.reset()
        try check(materialNavigation.selection == .init(), "A new project starts with no reveal target")

        let domain = "aoistitcher.grouping-guidance-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        try check(!defaults.bool(forKey: AppPreferences.skipGroupingPromptKey),
                  "New users see grouping guidance by default")
        defaults.set(true, forKey: AppPreferences.skipGroupingPromptKey)
        try check(UserDefaults(suiteName: domain)!.bool(forKey: AppPreferences.skipGroupingPromptKey),
                  "The opt-out preference survives reopening preferences")
        AppPreferences.restoreDefaults(in: defaults)
        try check(!defaults.bool(forKey: AppPreferences.skipGroupingPromptKey),
                  "Restoring application defaults can bring grouping guidance back")

        return checks
    }
}
