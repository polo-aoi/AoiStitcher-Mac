import Foundation

nonisolated enum CanvasScrollBehavior: String, Codable, CaseIterable, Identifiable {
    case zoom, pan

    var id: String { rawValue }
    var action: String { self == .zoom ? "缩放" : "平移" }
    var title: String { "\(action)查看" }

    static func reverseLabel(wheel: Self, gesture: Self, in workspace: AppWorkspace) -> String {
        // Even when a plain wheel pans, a held right button can zoom a stitch.
        switch (workspace == .longStitch ? .zoom : wheel, gesture) {
        case (.zoom, .pan): "反转滚轮缩放方向"
        case (.pan, .zoom): "反转双指滚动缩放方向"
        default: "反转滚动缩放方向"
        }
    }
}

nonisolated struct CanvasInteractionSettings: Equatable {
    var wheelBehavior: CanvasScrollBehavior = .zoom
    var gestureBehavior: CanvasScrollBehavior = .pan
    var zoomSensitivity: Double = 1
    var reverseZoom = false
    var panMode: DragPanMode = .rightMouse
    var panKey: LongStitchPanKey = .space

    // Build all guidance from the same values that dispatch input events.
    var drag: String { panMode.dragDescription(key: panKey) }
    var wheelHint: String { "滚轮\(wheelBehavior.action)" }
    var gestureHint: String { "双指滚动\(gestureBehavior.action)" }
    var panHint: String { "\(drag)平移" }
    var hint: String { "\(wheelHint) · \(gestureHint) · \(panHint)" }
    var instructions: String { "\(drag)画布，\(wheelHint)，\(gestureHint)，捏合缩放。" }

    static let stitchZoomShortcut = "右键 + 滚轮"
    var stitchWheelHint: String {
        wheelBehavior == .pan ? "\(wheelHint) · \(Self.stitchZoomShortcut)缩放" : wheelHint
    }
    var stitchInstructions: String {
        let wheel = wheelBehavior == .pan ? "滚轮平移，按住右键滚动可缩放" : wheelHint
        return "\(drag)画布，\(wheel)，\(gestureHint)，捏合缩放。"
    }

    func zoomDetails(in workspace: AppWorkspace) -> String {
        guard workspace == .longStitch || wheelBehavior == .zoom || gestureBehavior == .zoom else { return "" }
        var details = [String]()
        if zoomSensitivity != 1 {
            details.append("缩放灵敏度 " + String(format: "%.2f×", zoomSensitivity))
        }
        if reverseZoom {
            details.append(CanvasScrollBehavior.reverseLabel(wheel: wheelBehavior, gesture: gestureBehavior, in: workspace))
        }
        return details.joined(separator: " · ")
    }
}

nonisolated enum AppWorkspace: String, CaseIterable, Identifiable {
    case gridCollage, freeCanvas, longStitch

    var id: String { rawValue }
    var title: String {
        switch self {
        case .freeCanvas: return "自由画布"
        case .longStitch: return "长图拼接"
        case .gridCollage: return "标准拼图"
        }
    }
    var systemImage: String {
        switch self {
        case .freeCanvas: return "rectangle.on.rectangle"
        case .longStitch: return "rectangle.split.1x2"
        case .gridCollage: return "square.grid.2x2"
        }
    }
}

nonisolated enum QuickGroupPlacement: String {
    case top, bottom

    static let defaultValue: Self = .bottom

    var title: String { self == .top ? "最上方" : "最下方" }
    var shortTitle: String { self == .top ? "置顶" : "置底" }
    var symbol: String { self == .top ? "arrow.up.to.line" : "arrow.down.to.line" }

    func insertionIndex(groupCount: Int) -> Int {
        self == .top ? 0 : groupCount
    }
}

enum AppPreferences {
    static let defaultExportWidth = "2560"
    static let defaultExportPNG = true
    static let fixedExportFolderKey = "export.fixedFolder.v1"
    static let lastExportFolderKey = "lastExportDir"
    static let defaultGridExportPixels = "3000"
    static let freeCanvasExportEdgeKey = "freeCanvas.exportEdge"
    static let gridCollageExportEdgeKey = "gridCollage.exportEdge"
    static let gridCollageExportPixelsKey = "gridCollage.exportPixels"
    static let gridCollageExportFormatKey = "gridCollage.exportFormat"
    static let defaultGridExportFormat = "jpeg"
    static let defaultTheme = 1
    static let gridPanModeKey = "gridCollage.panMode"
    static let gridPanKeyKey = "gridCollage.panKey"
    static let workspaceOrderKey = "workspaceOrder.v1"
    static let skipGroupingPromptKey = "projectLibrary.skipGroupingPrompt"
    static let quickGroupPlacementKey = "projectLibrary.quickGroupPlacement"
    static let guideEnabledKey = "firstUse.enabled"
    static let guideSeenKey = "firstUse.seen.v1"
    static let guideDeviceKey = "firstUse.device"
    // Retired: selection guidance is always visible. Kept only for reset cleanup.
    static let materialSelectionHintDismissedKey = "projectLibrary.materialSelectionHintDismissed"
    static let canvasWheelBehaviorKey = "freeCanvas.wheelBehavior"
    static let canvasGestureBehaviorKey = "freeCanvas.gestureBehavior"
    static let canvasZoomSensitivityKey = "freeCanvas.zoomSensitivity"
    static let canvasReverseZoomKey = "freeCanvas.reverseZoom"
    static let canvasPanModeKey = "freeCanvas.panMode"
    static let canvasPanKeyKey = "freeCanvas.panKey"
    static let canvasPaperPlacementKey = "freeCanvas.paperPlacement"
    static let canvasInteractionKeys = [canvasWheelBehaviorKey, canvasGestureBehaviorKey,
        canvasZoomSensitivityKey, canvasReverseZoomKey, canvasPanModeKey, canvasPanKeyKey
    ]
    static let exportKeys = ["exportWidth", "exportPNG", freeCanvasExportEdgeKey,
                             gridCollageExportEdgeKey, gridCollageExportPixelsKey,
                             gridCollageExportFormatKey]
    // Read only for migration. Preserve it until the old library is available.
    static nonisolated let projectRootKey = "projectRootDirectory.v1"
    static nonisolated let defaultProjectRootName = "Projects"
    static let preferenceKeys = exportKeys + canvasInteractionKeys + [canvasPaperPlacementKey,
        "colorSchemeStyle", lastExportFolderKey, "lastGlobalWatermarkDir", "lastLocalWatermarkDir",
        gridPanModeKey, gridPanKeyKey, workspaceOrderKey, quickGroupPlacementKey] + guidancePreferenceKeys
    static let guidancePreferenceKeys = [skipGroupingPromptKey, materialSelectionHintDismissedKey,
                                         guideEnabledKey, guideSeenKey, guideDeviceKey]

    /// Project metadata is managed by the app. Photos stay at their source URLs.
    static nonisolated func projectRootURL() -> URL { defaultProjectRoot }

    static nonisolated var defaultProjectRoot: URL {
        LibraryEnvironment.libraryParent.appendingPathComponent(defaultProjectRootName, isDirectory: true)
    }

    // An explicitly chosen export folder survives
    // preference resets. Offline folders never prevent opening the save panel.
    static func exportFolder(in defaults: UserDefaults = .standard) -> URL? {
        for key in [fixedExportFolderKey, lastExportFolderKey] {
            guard let path = defaults.string(forKey: key), (path as NSString).isAbsolutePath else { continue }
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
               FileManager.default.isWritableFile(atPath: path) {
                return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
        }
        return nil
    }

    static func workspaceOrder(from storedOrder: String) -> [AppWorkspace] {
        let identifiers = (try? JSONDecoder().decode([String].self, from: Data(storedOrder.utf8))) ?? []
        var order: [AppWorkspace] = []
        // Keep every workspace exactly once, including newly added functions.
        for workspace in identifiers.compactMap(AppWorkspace.init(rawValue:)) + AppWorkspace.allCases {
            if !order.contains(workspace) { order.append(workspace) }
        }
        return order
    }

    static func encodeWorkspaceOrder(_ order: [AppWorkspace]) -> String {
        guard let data = try? JSONEncoder().encode(order.map(\.rawValue)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func exportWidth(_ text: String) -> Int? {
        guard let width = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...16384).contains(width) else { return nil }
        return width
    }

    static func exportPixels(_ text: String) -> Int? {
        guard let pixels = exportWidth(text), pixels >= ExportSizing.minimumPixels else { return nil }
        return pixels
    }

    static func restoreFreeCanvasExportDefaults(in defaults: UserDefaults = .standard) {
        defaults.set(defaultExportWidth, forKey: "exportWidth")
        defaults.set(defaultExportPNG, forKey: "exportPNG")
        defaults.set(ExportEdge.short.rawValue, forKey: freeCanvasExportEdgeKey)
    }

    static func restoreExportDefaults(in defaults: UserDefaults = .standard) {
        restoreFreeCanvasExportDefaults(in: defaults)
        restoreGridCollageExportDefaults(in: defaults)
    }

    static func restoreGridCollageExportDefaults(in defaults: UserDefaults = .standard) {
        defaults.set(defaultGridExportPixels, forKey: gridCollageExportPixelsKey)
        defaults.set(ExportEdge.short.rawValue, forKey: gridCollageExportEdgeKey)
        defaults.set(defaultGridExportFormat, forKey: gridCollageExportFormatKey)
    }

    static func restoreDefaults(in defaults: UserDefaults = .standard) {
        restoreExportDefaults(in: defaults)
        restoreCanvasInteractionDefaults(in: defaults)
        restoreFreeCanvasPaperDefaults(in: defaults)
        defaults.set(defaultTheme, forKey: "colorSchemeStyle")
        restoreGridCollageInteractionDefaults(in: defaults)
        defaults.removeObject(forKey: workspaceOrderKey)
        defaults.removeObject(forKey: quickGroupPlacementKey)
        restoreGuidanceDefaults(in: defaults)
        for key in preferenceKeys where key.hasPrefix("last") { defaults.removeObject(forKey: key) }
    }

    static func prepareFirstUseGuides(hasProjects: Bool, in defaults: UserDefaults = .standard) {
        // Only decide once. An explicit replay must also work after creating a project.
        guard defaults.object(forKey: guideSeenKey) == nil else { return }
        let hasExportHistory = defaults.string(forKey: lastExportFolderKey)?.isEmpty == false
        if (hasProjects || hasExportHistory),
           defaults.object(forKey: guideEnabledKey) == nil {
            defaults.set(false, forKey: guideEnabledKey)
        }
        defaults.set(0, forKey: guideSeenKey)
    }

    static func restoreGuidanceDefaults(in defaults: UserDefaults = .standard) {
        for key in guidancePreferenceKeys { defaults.removeObject(forKey: key) }
        defaults.set(0, forKey: guideSeenKey)
    }

    static func restoreCanvasInteractionDefaults(in defaults: UserDefaults = .standard) {
        for key in canvasInteractionKeys { defaults.removeObject(forKey: key) }
    }

    static func restoreFreeCanvasPaperDefaults(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: canvasPaperPlacementKey)
    }

    static func restoreGridCollageInteractionDefaults(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: gridPanModeKey)
        defaults.removeObject(forKey: gridPanKeyKey)
    }
}
