import Foundation
import CoreGraphics

enum PreferencesRegressionTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            guard value else { fatalError("FAIL: " + message) }
            checks += 1
        }
        let domain = "aoistitcher.preference-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let tips = FirstUseTip.allCases
        func pendingTips(in store: UserDefaults) -> [FirstUseTip] {
            let enabled = store.object(forKey: AppPreferences.guideEnabledKey) as? Bool ?? true
            let seen = store.object(forKey: AppPreferences.guideSeenKey) as? Int
            return tips.filter { $0.shouldShow(enabled: enabled, seen: seen) }
        }
        check(pendingTips(in: defaults).isEmpty, "Wait for the project library before presenting a tip")
        AppPreferences.prepareFirstUseGuides(hasProjects: false, in: defaults)
        check(pendingTips(in: defaults) == [.welcome, .materials, .grid, .canvas, .stitch],
              "A new installation starts with five independent guides")
        check(tips.compactMap(\.workspace) == AppWorkspace.allCases, "Each editor has a guide")
        var seen = 0
        for tip in [FirstUseTip.stitch, .welcome, .canvas, .grid, .materials] {
            let remaining = pendingTips(in: defaults)
            seen |= tip.rawValue
            defaults.set(seen, forKey: AppPreferences.guideSeenKey)
            AppPreferences.prepareFirstUseGuides(hasProjects: true, in: defaults)
            check(remaining.contains(tip) && pendingTips(in: UserDefaults(suiteName: domain)!) == remaining.filter { $0 != tip },
                  "Visiting \(tip) only consumes that guide, including after opening a project and restarting")
        }
        defaults.set(true, forKey: AppPreferences.skipGroupingPromptKey)
        defaults.set(false, forKey: AppPreferences.guideEnabledKey)
        defaults.set(0, forKey: AppPreferences.guideSeenKey)
        check(pendingTips(in: defaults).isEmpty, "Skipping all guides also hides unvisited ones")
        defaults.set(true, forKey: AppPreferences.guideEnabledKey)
        AppPreferences.prepareFirstUseGuides(hasProjects: true, in: defaults)
        check(pendingTips(in: defaults) == tips && defaults.bool(forKey: AppPreferences.skipGroupingPromptKey),
              "Replaying guides leaves grouping confirmations alone")
        for hasProjects in [true, false] {
            defaults.removePersistentDomain(forName: domain)
            if !hasProjects { defaults.set("/tmp", forKey: AppPreferences.lastExportFolderKey) }
            AppPreferences.prepareFirstUseGuides(hasProjects: hasProjects, in: defaults)
            check(pendingTips(in: defaults).isEmpty, "Projects or previous exports suppress first-run tips on upgrade")
            AppPreferences.restoreGuidanceDefaults(in: defaults)
            AppPreferences.prepareFirstUseGuides(hasProjects: hasProjects, in: defaults)
            check(pendingTips(in: defaults) == tips, "An explicit reset can restore guides for an existing installation")
        }
        defaults.removePersistentDomain(forName: domain)
        defaults.set("2200", forKey: "exportWidth")
        defaults.set(false, forKey: "exportPNG")
        defaults.set(ExportEdge.long.rawValue, forKey: AppPreferences.freeCanvasExportEdgeKey)
        defaults.set(ExportEdge.long.rawValue, forKey: AppPreferences.gridCollageExportEdgeKey)
        defaults.set("4000", forKey: AppPreferences.gridCollageExportPixelsKey)
        defaults.set(GridCollageExportFormat.png.rawValue, forKey: AppPreferences.gridCollageExportFormatKey)
        defaults.set(2, forKey: "colorSchemeStyle")
        defaults.set("/tmp", forKey: "lastExportDir")
        defaults.set("untouched", forKey: "unrelated-value")
        defaults.set(DragPanMode.keyboard.rawValue, forKey: AppPreferences.gridPanModeKey)
        defaults.set(LongStitchPanKey.command.rawValue, forKey: AppPreferences.gridPanKeyKey)
        defaults.set(CanvasPaperPlacement.cover.rawValue, forKey: AppPreferences.canvasPaperPlacementKey)
        let defaultWorkspaces: [AppWorkspace] = [.gridCollage, .freeCanvas, .longStitch]
        let legacyWorkspaceOrder = #"["border","longStitch","compression","freeCanvas","gridCollage","longStitch","unknown"]"#
        defaults.set(legacyWorkspaceOrder, forKey: AppPreferences.workspaceOrderKey)
        check(AppPreferences.workspaceOrder(from: "") == defaultWorkspaces &&
              AppPreferences.workspaceOrder(from: "[]") == defaultWorkspaces,
              "Empty workspace preferences use standard collage, free canvas and long stitch")
        check(AppPreferences.workspaceOrder(from: legacyWorkspaceOrder) == [.longStitch, .freeCanvas, .gridCollage],
              "Legacy workspace order drops removed tools and duplicates while preserving remaining custom order")
        check(AppPreferences.workspaceOrder(from: #"["compression","freeCanvas","border"]"#) == [.freeCanvas, .gridCollage, .longStitch],
              "Legacy partial workspace order fills missing supported tools without restoring removed ones")
        let customWorkspaces: [AppWorkspace] = [.longStitch, .gridCollage, .freeCanvas]
        check(AppPreferences.workspaceOrder(from: AppPreferences.encodeWorkspaceOrder(customWorkspaces)) == customWorkspaces,
              "The remaining workspace order survives saving and reopening")
        AppPreferences.restoreFreeCanvasExportDefaults(in: defaults)
        check(defaults.string(forKey: "exportWidth") == "2560" && defaults.bool(forKey: "exportPNG") &&
              defaults.string(forKey: AppPreferences.freeCanvasExportEdgeKey) == ExportEdge.short.rawValue,
              "Free-canvas export reset restores pixels, edge and format")
        check(defaults.string(forKey: AppPreferences.gridCollageExportEdgeKey) == ExportEdge.long.rawValue &&
              defaults.string(forKey: AppPreferences.gridCollageExportPixelsKey) == "4000" &&
              defaults.string(forKey: AppPreferences.gridCollageExportFormatKey) == GridCollageExportFormat.png.rawValue,
              "Free-canvas export reset preserves standard-collage export settings")
        AppPreferences.restoreExportDefaults(in: defaults)
        check(defaults.string(forKey: AppPreferences.gridCollageExportEdgeKey) == ExportEdge.short.rawValue &&
              defaults.string(forKey: AppPreferences.gridCollageExportPixelsKey) == AppPreferences.defaultGridExportPixels &&
              defaults.string(forKey: AppPreferences.gridCollageExportFormatKey) == GridCollageExportFormat.jpeg.rawValue,
              "Full export reset restores standard-collage pixels, short edge and JPEG")
        check(defaults.integer(forKey: "colorSchemeStyle") == 2 && defaults.string(forKey: "lastExportDir") == "/tmp", "Export reset preserves theme and remembered folders")
        check(defaults.string(forKey: AppPreferences.gridPanModeKey) == DragPanMode.keyboard.rawValue &&
              defaults.string(forKey: AppPreferences.gridPanKeyKey) == LongStitchPanKey.command.rawValue,
              "Export reset preserves standard collage shortcuts")
        check(defaults.string(forKey: AppPreferences.workspaceOrderKey) == legacyWorkspaceOrder,
              "Export reset preserves the customized workspace order")
        check(defaults.string(forKey: AppPreferences.canvasPaperPlacementKey) == CanvasPaperPlacement.cover.rawValue,
              "Export reset preserves the default paper placement")
        AppPreferences.restoreCanvasInteractionDefaults(in: defaults)
        check(defaults.string(forKey: AppPreferences.canvasPaperPlacementKey) == CanvasPaperPlacement.cover.rawValue,
              "Restoring canvas interaction settings preserves the paper placement default")
        AppPreferences.restoreFreeCanvasPaperDefaults(in: defaults)
        check(defaults.object(forKey: AppPreferences.canvasPaperPlacementKey) == nil,
              "Paper placement has its own reset scope")
        defaults.set(true, forKey: AppPreferences.skipGroupingPromptKey)
        defaults.set(true, forKey: AppPreferences.materialSelectionHintDismissedKey)
        AppPreferences.restoreGuidanceDefaults(in: defaults)
        check(defaults.object(forKey: AppPreferences.skipGroupingPromptKey) == nil &&
              defaults.object(forKey: AppPreferences.materialSelectionHintDismissedKey) == nil,
              "Guidance reset restores grouping prompts and clears the retired selection-hint opt-out")
        check(defaults.integer(forKey: "colorSchemeStyle") == 2 && defaults.string(forKey: "lastExportDir") == "/tmp",
              "Guidance reset preserves appearance and remembered export location")
        AppPreferences.restoreDefaults(in: defaults)
        check(defaults.integer(forKey: "colorSchemeStyle") == 1 && defaults.object(forKey: "lastExportDir") == nil, "Software reset restores theme and remembered folders")
        check(defaults.string(forKey: "unrelated-value") == "untouched", "Software reset affects only owned preferences")
        check(defaults.object(forKey: AppPreferences.gridPanModeKey) == nil &&
              defaults.object(forKey: AppPreferences.gridPanKeyKey) == nil,
              "Software reset removes standard collage overrides so the default drag mode returns")
        check(defaults.object(forKey: AppPreferences.workspaceOrderKey) == nil &&
              AppPreferences.workspaceOrder(from: defaults.string(forKey: AppPreferences.workspaceOrderKey) ?? "") == defaultWorkspaces,
              "Software reset restores the three-tool default workspace order")
        defaults.set(CanvasPaperPlacement.cover.rawValue, forKey: AppPreferences.canvasPaperPlacementKey)
        AppPreferences.restoreDefaults(in: defaults)
        check(defaults.object(forKey: AppPreferences.canvasPaperPlacementKey) == nil,
              "Restoring all software defaults also restores complete-fit paper placement")
        check(AppPreferences.exportWidth(" 2200 ") == 2200, "Width validation accepts whitespace")
        check(["0", "-1", "16385", "abc", "1.5"].allSatisfy { AppPreferences.exportWidth($0) == nil }, "Width validation rejects invalid and unsafe dimensions")
        check(AppPreferences.exportWidth("1") == 1 && AppPreferences.exportPixels("1") == nil &&
              AppPreferences.exportPixels("200") == 200,
              "Collage export enforces its 200-pixel minimum without changing long-stitch input")
        let decoder = JSONDecoder()
        let missingSize = try decoder.decode(LongStitchSettings.self, from: Data("{}".utf8))
        check(missingSize.exportPixels == "1440" && missingSize.exportEdge == .short,
              "Missing long-stitch dimensions default to a 1440 px short edge")
        let migrationCases: [(String, DragPanMode)] = [
            (#"{}"#, .rightMouse),
            (#"{"rightMousePanEnabled":true,"keyboardPanEnabled":true}"#, .rightMouse),
            (#"{"rightMousePanEnabled":true,"keyboardPanEnabled":false}"#, .rightMouse),
            (#"{"rightMousePanEnabled":false,"keyboardPanEnabled":true}"#, .keyboard),
            (#"{"rightMousePanEnabled":false,"keyboardPanEnabled":false}"#, .rightMouse),
            (#"{"panMode":"keyboard","rightMousePanEnabled":true,"keyboardPanEnabled":false}"#, .keyboard)
        ]
        for (json, expectedMode) in migrationCases {
            let settings = try decoder.decode(LongStitchSettings.self, from: Data(json.utf8))
            check(settings.panMode == expectedMode, "Legacy settings migrate to the expected exclusive drag mode: " + json)
            check(settings.rightMousePanEnabled != settings.keyboardPanEnabled,
                  "Migrated settings enable exactly one drag mode")
        }

        var margins = LongStitchSettings()
        check(margins.marginMode == .bottom && margins.watermarkEdges == [.bottom],
              "Existing defaults show the single bottom slider")
        let stampID = UUID()
        margins.bottom.watermarkID = stampID
        margins.bottom.usesWatermark = true
        margins.bottom.offsetX = -0.4
        margins.bottom.watermarkScale = 0.58
        margins.left.size = 66
        margins.applyMarginMode(.uniform)
        check(margins.marginMode == .uniform && margins.watermarkEdges.count == 4 &&
              LongStitchEdge.allCases.allSatisfy { margins[$0].size == 150 },
              "Uniform mode uses the active bottom margin for all four sides")
        margins.setUniformMarginSize(36.2)
        check(LongStitchEdge.allCases.allSatisfy { margins[$0].size == 36 },
              "Changing a unified control rounds all four values consistently")
        let equal = margins
        margins.applyMarginMode(.custom)
        check(margins == equal, "Unlinking leaves all four sizes intact")
        margins.left.size = 18
        margins.right.isEnabled = false
        check(margins.marginMode == .custom && margins.watermarkEdges == [.top, .bottom, .left] &&
              margins.bottom.size == 36 && margins.top.size == 36,
              "Custom mode permits independent edits and excludes disabled watermark targets")
        let custom = margins
        let restored = try decoder.decode(LongStitchSettings.self, from: JSONEncoder().encode(margins))
        check(restored == custom && restored.marginMode == .custom, "Asymmetric layouts round-trip unchanged")
        margins.applyMarginMode(.off)
        check(margins.marginMode == .off && margins.watermarkEdges.isEmpty && margins.left.size == 18 &&
              margins.bottom.watermarkID == stampID && margins.bottom.usesWatermark,
              "Turning margins off preserves watermarks and previous sizes")
        margins.applyMarginMode(.bottom)
        check(margins.bottom == custom.bottom && margins.top.watermarkID == nil && margins.top.isEnabled == false,
              "Re-enabling the bottom restores its own watermark and placement")
        margins.applyMarginMode(.uniform)
        margins.setUniformMarginSize(20000)
        check(LongStitchEdge.allCases.allSatisfy { margins[$0].size == 16_384 },
              "Manual input preserves the full supported range")
        margins.setUniformMarginSize(0)
        check(margins.watermarkEdges.isEmpty && margins.marginMode == .uniform,
              "Zero-size margins are not offered as invisible watermark targets")
        margins.applyMarginMode(.bottom)
        check(margins.bottom.size > 0 && margins.watermarkEdges == [.bottom],
              "A shortcut from zero-size restores a visible margin")
        margins.setUniformMarginSize(24)
        margins.applyMarginMode(.uniform)
        let withMargins = LongStitchLayout(aspects: [1,1], settings: margins)
        margins.applyMarginMode(.off)
        let withoutMargins = LongStitchLayout(aspects: [1,1], settings: margins)
        check(withMargins.canvasSize.width == withoutMargins.canvasSize.width + 48 &&
              withMargins.canvasSize.height == withoutMargins.canvasSize.height + 48,
              "Equal margins add the exact number of pixels to the output")

        let libraryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: libraryDirectory) }
        let library = WatermarkLibraryStore(directoryURL: libraryDirectory)
        let legacyJSON = #"{"rightMousePanEnabled":false,"keyboardPanEnabled":true,"panKey":"command","spacing":31,"exportShortEdge":"3200"}"#
        defaults.set(Data(legacyJSON.utf8), forKey: LongStitchPreferences.settingsKey)
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        let preferences = LongStitchPreferences(defaults: defaults, library: library)
        check(preferences.settings.panMode == .keyboard && preferences.settings.panKey == .command,
              "Loading saved legacy preferences preserves a keyboard-only choice and its key")
        check(preferences.settings.exportPixels == "3200" && preferences.settings.exportEdge == .short,
              "Legacy long-stitch short-edge pixels migrate without changing their meaning")
        preferences.settings.panMode = .rightMouse
        preferences.settings.exportEdge = .long
        try preferences.flushSettings()
        let saved = try decoder.decode(LongStitchSettings.self,
                                       from: defaults.data(forKey: LongStitchPreferences.settingsKey)!)
        check(saved.panMode == .rightMouse && saved.panKey == .command &&
              saved.spacing == 31 && saved.exportPixels == "3200" && saved.exportEdge == .long,
              "Saving a new drag mode preserves the chosen key and long-edge export preference")
        let reopened = LongStitchPreferences(defaults: defaults, library: library)
        check(reopened.settings == saved, "The exclusive drag mode survives reopening preferences")
        reopened.settings.direction = .horizontal
        reopened.settings.top = LongStitchMargin(isEnabled: true, size: 80)
        reopened.restorePreferenceDefaults()
        check(reopened.settings.direction == .horizontal && reopened.settings.spacing == 31 &&
              reopened.settings.top.size == 80 && reopened.settings.exportPixels == "1440" &&
              reopened.settings.exportEdge == .short && reopened.settings.panKey == .space,
              "Software preference reset preserves the current long-stitch layout")
        reopened.settings.exportPixels = "4000"
        reopened.settings.exportEdge = .long
        reopened.settings.panMode = .keyboard
        reopened.restoreLayoutDefaults()
        check(reopened.settings.spacing == 20 && !reopened.settings.top.isEnabled &&
              reopened.settings.exportPixels == "4000" && reopened.settings.exportEdge == .long &&
              reopened.settings.panMode == .keyboard,
              "Layout reset does not change export or interaction preferences")
        reopened.restoreExportDefaults()
        check(reopened.settings.exportPixels == "1440" && reopened.settings.exportEdge == .short &&
              reopened.settings.panMode == .keyboard,
              "Long-stitch export reset preserves interaction preferences")

        var sizing = LongStitchSettings(spacing: 20,
            top: LongStitchMargin(isEnabled: true, size: 10),
            bottom: LongStitchMargin(isEnabled: true, size: 20),
            exportPixels: "3000", exportEdge: .long)
        let longLayout = LongStitchLayout(aspects: [0.5, 0.5], settings: sizing)
        check(longLayout.sizingError == nil && longLayout.contentRect.height == 3000 &&
              longLayout.canvasSize.height == 3030 && longLayout.canvasSize.width == 745,
              "Long-edge pixels apply before top and bottom margins are added")
        sizing.exportEdge = .short
        let shortLayout = LongStitchLayout(aspects: [0.5, 0.5], settings: sizing)
        check(shortLayout.sizingError == nil && shortLayout.contentRect.width == 3000 &&
              shortLayout.canvasSize.height == 12050,
              "Short-edge pixels also exclude margins")
        sizing.exportEdge = .long
        sizing.spacing = 3500
        check(LongStitchLayout(aspects: [0.5, 0.5], settings: sizing).sizingError != nil,
              "Long-edge export rejects an edge shorter than the photo spacing")
        reopened.restoreDefaults()
        let reset = try decoder.decode(LongStitchSettings.self,
                                       from: defaults.data(forKey: LongStitchPreferences.settingsKey)!)
        check(reset.panMode == .rightMouse && reset.panKey == .space,
              "Restoring long-stitch defaults persists right-mouse dragging with Space as the alternate key")
        return checks
    }
}
