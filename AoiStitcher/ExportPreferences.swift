import SwiftUI

/// A text field may temporarily be empty. Only a validated set of values is
/// written, using the original keys so existing installations keep their choices.
struct ExportDraft: Equatable {
    let workspace: AppWorkspace
    var pixels: String
    var edge: ExportEdge
    var png: Bool

    static func standard(for workspace: AppWorkspace) -> Self {
        switch workspace {
        case .freeCanvas:
            Self(workspace: workspace, pixels: AppPreferences.defaultExportWidth, edge: .short,
                 png: AppPreferences.defaultExportPNG)
        case .gridCollage:
            Self(workspace: workspace, pixels: AppPreferences.defaultGridExportPixels, edge: .short,
                 png: AppPreferences.defaultGridExportFormat == "png")
        case .longStitch:
            from(LongStitchSettings())
        }
    }

    static func from(_ settings: LongStitchSettings) -> Self {
        Self(workspace: .longStitch, pixels: settings.exportPixels,
             edge: settings.exportEdge, png: settings.exportPNG)
    }

    static func load(_ workspace: AppWorkspace, in defaults: UserDefaults = .standard,
                     longSettings: LongStitchSettings = LongStitchSettings()) -> Self {
        var draft = standard(for: workspace)
        switch workspace {
        case .freeCanvas:
            draft.pixels = defaults.string(forKey: "exportWidth") ?? draft.pixels
            draft.edge = ExportEdge(rawValue: defaults.string(forKey: AppPreferences.freeCanvasExportEdgeKey) ?? "") ?? .short
            draft.png = defaults.object(forKey: "exportPNG") as? Bool ?? draft.png
        case .gridCollage:
            draft.pixels = defaults.string(forKey: AppPreferences.gridCollageExportPixelsKey) ?? draft.pixels
            draft.edge = ExportEdge(rawValue: defaults.string(forKey: AppPreferences.gridCollageExportEdgeKey) ?? "") ?? .short
            if let raw = defaults.string(forKey: AppPreferences.gridCollageExportFormatKey),
               let format = GridCollageExportFormat(rawValue: raw) { draft.png = format == .png }
        case .longStitch:
            draft = from(longSettings)
        }
        draft.pixels = draft.pixelValue.map(String.init) ?? standard(for: workspace).pixels
        return draft
    }

    var pixelValue: Int? {
        workspace == .longStitch ? AppPreferences.exportWidth(pixels) : AppPreferences.exportPixels(pixels)
    }

    var summary: String { "\(edge.title) \(pixels) px · \(png ? "PNG" : "JPEG")" }

    func validate(logicalSize: CGSize? = nil, aspects: [CGFloat] = [],
                  longSettings: LongStitchSettings = LongStitchSettings()) -> (size: CGSize?, error: String?) {
        guard let value = pixelValue else {
            let min = workspace == .longStitch ? 1 : ExportSizing.minimumPixels
            return (nil, "请输入 \(min) 至 \(ExportSizing.maximumDimension) 的整数。")
        }
        if workspace == .longStitch, !aspects.isEmpty {
            let layout = LongStitchLayout(aspects: aspects, settings: applying(to: longSettings, value: value))
            if let error = layout.sizingError { return (nil, error) }
            return (layout.canvasSize, nil)
        }
        if let logicalSize, workspace != .longStitch {
            do { return (try ExportSizing.outputSize(for: logicalSize, pixels: value, edge: edge), nil) }
            catch { return (nil, error.localizedDescription) }
        }
        if edge == .short && Int64(value) * Int64(value) > ExportSizing.maximumPixelCount {
            return (nil, "短边超过 8000 px，成品将超过 6400 万像素。请减小数值或改用长边。")
        }
        return (nil, nil)
    }

    /// Merge into the latest layout. Never write back a stale snapshot of margins or watermarks.
    private func applying(to current: LongStitchSettings, value: Int) -> LongStitchSettings {
        var updated = current
        updated.exportPixels = String(value)
        updated.exportEdge = edge
        updated.exportPNG = png
        return updated
    }

    @discardableResult
    func save(in defaults: UserDefaults, preferences: LongStitchPreferences,
              logicalSize: CGSize? = nil, aspects: [CGFloat] = []) -> Bool {
        guard let value = pixelValue, validate(logicalSize: logicalSize, aspects: aspects,
                                              longSettings: preferences.settings).error == nil else { return false }
        switch workspace {
        case .freeCanvas:
            defaults.set(String(value), forKey: "exportWidth")
            defaults.set(edge.rawValue, forKey: AppPreferences.freeCanvasExportEdgeKey)
            defaults.set(png, forKey: "exportPNG")
        case .gridCollage:
            defaults.set(String(value), forKey: AppPreferences.gridCollageExportPixelsKey)
            defaults.set(edge.rawValue, forKey: AppPreferences.gridCollageExportEdgeKey)
            defaults.set(png ? "png" : "jpeg", forKey: AppPreferences.gridCollageExportFormatKey)
        case .longStitch:
            preferences.settings = applying(to: preferences.settings, value: value)
        }
        return true
    }
}

/// A second window may save the same tool while this form is still being edited.
/// Merge independent changes and ask before overwriting a conflicting value.
struct ExportEditingState {
    var draft: ExportDraft {
        didSet {
            if draft == stored { original = stored }
        }
    }
    private(set) var stored: ExportDraft
    private var original: ExportDraft

    init(_ value: ExportDraft) {
        draft = value
        original = value
        stored = value
    }

    var changed: Bool { draft != stored }

    var hasConflict: Bool {
        conflicts(\.pixels) || conflicts(\.edge) || conflicts(\.png)
    }

    private func conflicts<Value: Equatable>(_ key: KeyPath<ExportDraft, Value>) -> Bool {
        let base = original[keyPath: key]
        let local = draft[keyPath: key]
        let remote = stored[keyPath: key]
        return local != base && remote != base && local != remote
    }

    mutating func receive(_ latest: ExportDraft) {
        guard latest.workspace == draft.workspace, latest != stored else { return }
        merge(\.pixels, from: latest)
        merge(\.edge, from: latest)
        merge(\.png, from: latest)
        stored = latest
        if draft == latest { original = latest }
    }

    private mutating func merge<Value: Equatable>(_ key: WritableKeyPath<ExportDraft, Value>, from latest: ExportDraft) {
        if draft[keyPath: key] == stored[keyPath: key] || draft[keyPath: key] == latest[keyPath: key] {
            draft[keyPath: key] = latest[keyPath: key]
            original[keyPath: key] = latest[keyPath: key]
        }
    }
}

/// The application settings window and all three editor panels use this same form.
struct ExportSettingsView: View {
    let workspace: AppWorkspace
    let defaults: UserDefaults
    @ObservedObject var preferences: LongStitchPreferences
    var logicalSize: CGSize?
    var aspects: [CGFloat]
    var onDone: (() -> Void)?
    var onEditingChanged: ((Bool) -> Void)?
    @State private var edit: ExportEditingState
    @State private var overwriteTarget: ExportDraft?
    @FocusState private var editingPixels: Bool

    init(workspace: AppWorkspace, defaults: UserDefaults = .standard,
         preferences: LongStitchPreferences? = nil,
         logicalSize: CGSize? = nil, aspects: [CGFloat] = [], onDone: (() -> Void)? = nil,
         onEditingChanged: ((Bool) -> Void)? = nil) {
        let preferences = preferences ?? LongStitchPreferences.shared
        self.onEditingChanged = onEditingChanged
        self.workspace = workspace
        self.defaults = defaults
        self.preferences = preferences
        self.logicalSize = logicalSize
        self.aspects = aspects
        self.onDone = onDone
        let initial = ExportDraft.load(workspace, in: defaults, longSettings: preferences.settings)
        _edit = State(initialValue: ExportEditingState(initial))
    }

    private var isPanel: Bool { onDone != nil }
    private var changed: Bool { edit.changed }
    private var draft: ExportDraft { edit.draft }
    private var stored: ExportDraft { edit.stored }

    var body: some View {
        let validation = draft.validate(logicalSize: logicalSize, aspects: aspects, longSettings: preferences.settings)
        VStack(alignment: .leading, spacing: 13) {
            if isPanel { Text("\(workspace.title)导出设置").font(.headline) }
            HStack {
                Text("尺寸基准")
                Spacer()
                AppSegmentedPicker("尺寸基准", selection: $edit.draft.edge,
                                   options: ExportEdge.allCases.map { AppSegment($0.title, value: $0) })
                    .frame(width: 174)
            }
            HStack {
                Text("\(draft.edge.title)像素")
                Spacer()
                TextField(ExportDraft.standard(for: workspace).pixels, text: $edit.draft.pixels)
                    .textFieldStyle(.appRoundedBorder).frame(width: 106)
                    .focused($editingPixels)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("\(workspace.title)\(draft.edge.title)像素")
                    .onSubmit { save() }
                Text("px").foregroundStyle(.secondary)
            }
            HStack {
                Text("图片格式")
                Spacer()
                AppSegmentedPicker("图片格式", selection: $edit.draft.png,
                                   options: [AppSegment("PNG", value: true), AppSegment("JPEG", value: false)])
                    .frame(width: 174)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let error = validation.error {
                    Text(error).foregroundStyle(AppPalette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let size = validation.size {
                    HStack {
                        Text(workspace == .longStitch ? "含留白尺寸" : "最终尺寸")
                        Spacer()
                        Text("\(Int(size.width)) × \(Int(size.height)) px")
                            .monospacedDigit().fontWeight(.medium)
                    }
                }
                if validation.error == nil {
                    Text(workspace == .longStitch
                         ? "基准尺寸包含照片和间距，四边留白会额外增加成品尺寸。"
                         : "按画布比例自动计算另一边。")
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: isPanel ? (workspace == .longStitch ? 58 : 44) : 36,
                   alignment: .leading)
            Divider()
            HStack(spacing: 8) {
                Button("恢复默认") {
                    editingPixels = false
                    edit.draft = .standard(for: workspace)
                }
                .disabled(draft == .standard(for: workspace))
                .help("填入\(workspace.title)的默认参数，保存后生效")
                Spacer()
                Button(isPanel ? "取消" : "撤销修改") {
                    editingPixels = false
                    edit = ExportEditingState(stored)
                    onDone?()
                }
                .disabled(!isPanel && !changed)
                .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(.appPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validation.error != nil || (!isPanel && !changed))
            }
            if !isPanel {
                Text(changed ? "尚未保存，当前仍使用\(stored.summary)" : "已保存 · \(stored.summary)")
                    .font(.caption).foregroundStyle(AppPalette.secondaryText)
            }
        }
        .padding(isPanel ? 18 : 0)
        .frame(width: isPanel ? (workspace == .longStitch ? 360 : 340) : nil)
        .alert("另一窗口已修改导出设置", isPresented: Binding(
            get: { overwriteTarget != nil }, set: { if !$0 { overwriteTarget = nil } }
        ), presenting: overwriteTarget) { target in
            Button("继续编辑", role: .cancel) {}
            Button("采用最新设置") {
                reload()
                edit = ExportEditingState(stored)
            }
            Button("覆盖并保存", role: .destructive) { commit(replacing: target) }
        } message: { target in
            Text("最新设置为\(target.summary)。这里的修改为\(draft.summary)。")
        }
        .onAppear { reload() }
        .onChange(of: changed) { _, editing in onEditingChanged?(editing) }
        .onChange(of: ExportDraft.from(preferences.settings)) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)) { _ in
            reload()
        }
    }

    private func reload() {
        let latest = ExportDraft.load(workspace, in: defaults, longSettings: preferences.settings)
        guard latest != stored else { return }
        edit.receive(latest)
    }

    private func save() {
        commit(replacing: nil)
    }

    private func commit(replacing confirmed: ExportDraft?) {
        reload()
        if edit.hasConflict && confirmed != stored {
            overwriteTarget = stored
            return
        }
        guard draft.save(in: defaults, preferences: preferences,
                         logicalSize: logicalSize, aspects: aspects) else { return }
        editingPixels = false
        let saved = ExportDraft.load(workspace, in: defaults, longSettings: preferences.settings)
        edit = ExportEditingState(saved)
        onDone?()
    }
}
