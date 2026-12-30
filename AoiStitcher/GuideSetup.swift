import Foundation

enum GuideDevice: String, CaseIterable {
    case mouse, trackpad

    var title: String { self == .mouse ? "鼠标" : "触控板" }
    var symbol: String { self == .mouse ? "computermouse" : "hand.draw" }
    var mode: DragPanMode { self == .mouse ? .rightMouse : .keyboard }
    var reason: String {
        self == .mouse
            ? "右键拖动取景或移动画布，左键用来移动照片。"
            : "按住空格，用单指按下并拖动。双指捏合即可缩放。"
    }
}

/// A draft contains only the settings the guide can edit. In particular it never
/// takes ownership of the current collage, margins, watermark or export history.
struct GuideTool: Equatable {
    var input = CanvasInteractionSettings()
    var placement: CanvasPaperPlacement = .contain
    var output: ExportDraft
    var workspace: AppWorkspace { output.workspace }

    init(_ workspace: AppWorkspace, defaults: UserDefaults, long: LongStitchSettings) {
        output = ExportDraft.load(workspace, in: defaults, longSettings: long)
        func read<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        switch workspace {
        case .gridCollage:
            input.panMode = read(AppPreferences.gridPanModeKey, .rightMouse)
            input.panKey = read(AppPreferences.gridPanKeyKey, .space)
        case .freeCanvas:
            input.panMode = read(AppPreferences.canvasPanModeKey, .rightMouse)
            input.panKey = read(AppPreferences.canvasPanKeyKey, .space)
            input.wheelBehavior = read(AppPreferences.canvasWheelBehaviorKey, .zoom)
            input.gestureBehavior = read(AppPreferences.canvasGestureBehaviorKey, .pan)
            input.reverseZoom = defaults.bool(forKey: AppPreferences.canvasReverseZoomKey)
            let sensitivity = defaults.double(forKey: AppPreferences.canvasZoomSensitivityKey)
            input.zoomSensitivity = (0.25...3).contains(sensitivity) ? sensitivity : 1
            placement = read(AppPreferences.canvasPaperPlacementKey, .contain)
        case .longStitch:
            input = long.interaction
        }
    }

    /// Right drag and key + left drag are mutually exclusive. Treat the mode
    /// and its active key as one choice when another window changes them.
    fileprivate var dragKey: LongStitchPanKey? {
        get { input.panMode == .keyboard ? input.panKey : nil }
        set {
            input.panMode = newValue == nil ? .rightMouse : .keyboard
            if let newValue { input.panKey = newValue }
        }
    }

    var recommendedDevice: GuideDevice? {
        GuideDevice.allCases.first { device in
            var recommended = self
            recommended.recommend(device)
            return self == recommended
        }
    }

    var actions: String {
        switch workspace {
        case .gridCollage: return "\(input.drag)调整取景，滚轮或捏合缩放照片。"
        case .freeCanvas: return input.instructions
        case .longStitch: return input.stitchInstructions
        }
    }

    var additionalChoices: String {
        guard workspace != .gridCollage else { return "" }
        var choices = [String]()
        let zoom = input.zoomDetails(in: workspace)
        if !zoom.isEmpty { choices.append(zoom) }
        if workspace == .freeCanvas { choices.append("新纸张\(placement.title)") }
        return choices.joined(separator: " · ")
    }

    mutating func recommend(_ device: GuideDevice) {
        input.panMode = device.mode
        if device == .trackpad { input.panKey = .space }
        if workspace != .gridCollage {
            input.wheelBehavior = workspace == .longStitch ? LongStitchSettings.defaultWheelBehavior : .zoom
            input.gestureBehavior = .pan
        }
    }

    /// Only write edited fields. Another window may have adjusted a different
    /// slider or loaded a new composition while this sheet was open.
    fileprivate func saveChanges(from old: Self, defaults: UserDefaults, preferences: LongStitchPreferences) {
        func write<Value: Equatable>(_ path: KeyPath<Self, Value>, _ key: String) {
            if self[keyPath: path] != old[keyPath: path] { defaults.set(self[keyPath: path], forKey: key) }
        }
        switch workspace {
        case .gridCollage:
            write(\.input.panMode.rawValue, AppPreferences.gridPanModeKey)
            write(\.input.panKey.rawValue, AppPreferences.gridPanKeyKey)
        case .freeCanvas:
            write(\.input.panMode.rawValue, AppPreferences.canvasPanModeKey)
            write(\.input.panKey.rawValue, AppPreferences.canvasPanKeyKey)
            write(\.input.wheelBehavior.rawValue, AppPreferences.canvasWheelBehaviorKey)
            write(\.input.gestureBehavior.rawValue, AppPreferences.canvasGestureBehaviorKey)
            write(\.input.zoomSensitivity, AppPreferences.canvasZoomSensitivityKey)
            write(\.input.reverseZoom, AppPreferences.canvasReverseZoomKey)
            write(\.placement.rawValue, AppPreferences.canvasPaperPlacementKey)
        case .longStitch:
            var settings = preferences.settings
            settings.interaction = input
            if settings != preferences.settings { preferences.settings = settings }
        }
        if output != old.output { output.save(in: defaults, preferences: preferences) }
    }
}

enum GuideSaveError: Error, Equatable {
    case conflict
    case invalidExport(AppWorkspace, String)
    case unavailableFolder
}

struct GuideSetup: Equatable {
    var device: GuideDevice
    var fixedFolder: String
    private var tools: [GuideTool]

    init(defaults: UserDefaults, long: LongStitchSettings) {
        device = defaults.string(forKey: AppPreferences.guideDeviceKey).flatMap(GuideDevice.init(rawValue:)) ?? .mouse
        fixedFolder = defaults.string(forKey: AppPreferences.fixedExportFolderKey) ?? ""
        tools = AppWorkspace.allCases.map { GuideTool($0, defaults: defaults, long: long) }
    }

    subscript(workspace: AppWorkspace) -> GuideTool {
        get { tools[AppWorkspace.allCases.firstIndex(of: workspace)!] }
        set { tools[AppWorkspace.allCases.firstIndex(of: workspace)!] = newValue }
    }

    mutating func recommend(_ device: GuideDevice) {
        self.device = device
        for index in tools.indices { tools[index].recommend(device) }
    }

    var recommendedDevice: GuideDevice? {
        GuideDevice.allCases.first { device in tools.allSatisfy { $0.recommendedDevice == device } }
    }

    func hasSameControls(as original: Self) -> Bool {
        var restored = self
        restored.restoreControls(from: original)
        return restored == self
    }

    mutating func restoreControls(from original: Self) {
        device = original.device
        for index in tools.indices {
            let output = tools[index].output
            tools[index] = original.tools[index]
            tools[index].output = output
        }
    }

    /// Resolve each field against its original value before validating or
    /// writing anything. Unrelated changes made in Settings remain in place.
    func save(from original: Self, defaults: UserDefaults, preferences: LongStitchPreferences,
              replacingConflicts: Bool = false) throws {
        let latest = Self(defaults: defaults, long: preferences.settings)
        var pending = self
        func merge<T: Equatable>(_ path: WritableKeyPath<Self, T>) throws {
            let old = original[keyPath: path]
            let other = latest[keyPath: path]
            if self[keyPath: path] == old {
                pending[keyPath: path] = other
            } else if other != old && other != self[keyPath: path] && !replacingConflicts {
                throw GuideSaveError.conflict
            }
        }
        try merge(\.device)
        try merge(\.fixedFolder)
        for tool in AppWorkspace.allCases {
            try merge(\.[tool].dragKey)
            if pending[tool].input.panMode == .rightMouse {
                pending[tool].input.panKey = latest[tool].input.panKey
            }
            try merge(\.[tool].input.wheelBehavior)
            try merge(\.[tool].input.gestureBehavior)
            try merge(\.[tool].input.zoomSensitivity)
            try merge(\.[tool].input.reverseZoom)
            try merge(\.[tool].placement)
            try merge(\.[tool].output.edge)
            try merge(\.[tool].output.pixels)
            try merge(\.[tool].output.png)
            let output = pending[tool].output
            if output != latest[tool].output, let error = output.validate().error {
                throw GuideSaveError.invalidExport(tool, error)
            }
        }
        if pending.fixedFolder != latest.fixedFolder, !pending.fixedFolder.isEmpty {
            var isDirectory: ObjCBool = false
            guard (pending.fixedFolder as NSString).isAbsolutePath,
                  FileManager.default.fileExists(atPath: pending.fixedFolder, isDirectory: &isDirectory),
                  isDirectory.boolValue, FileManager.default.isWritableFile(atPath: pending.fixedFolder)
            else { throw GuideSaveError.unavailableFolder }
        }

        if pending.device != latest.device {
            defaults.set(pending.device.rawValue, forKey: AppPreferences.guideDeviceKey)
        }
        if pending.fixedFolder != latest.fixedFolder {
            if pending.fixedFolder.isEmpty {
                defaults.removeObject(forKey: AppPreferences.fixedExportFolderKey)
            } else {
                defaults.set(pending.fixedFolder, forKey: AppPreferences.fixedExportFolderKey)
            }
        }
        for tool in AppWorkspace.allCases where pending[tool] != latest[tool] {
            pending[tool].saveChanges(from: latest[tool], defaults: defaults, preferences: preferences)
        }
    }
}
