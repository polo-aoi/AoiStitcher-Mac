import SwiftUI

/// The same editor can be opened by itself from a first-use tip or visited as
/// part of the full walkthrough. The path remembers quick review and edit links.
private enum GuidePage: Hashable {
    case device, tool(AppWorkspace), export, review
    static let steps: [Self] = [.device] + AppWorkspace.allCases.map(Self.tool) + [.export, .review]

    var title: LocalizedStringKey {
        switch self {
        case .device: "你更习惯用哪种设备？"
        case .tool(.gridCollage): "标准拼图 · 调整取景"
        case .tool(.freeCanvas): "自由画布 · 移动与缩放"
        case .tool(.longStitch): "长图拼接 · 浏览与排序"
        case .export: "选择常用的导出方式"
        case .review: "确认你的设置"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .device: "选择设备后，三个工具会预填推荐操作。你也可以逐个试用、单独调整。"
        case .tool(.gridCollage): "左键把照片拖到另一格即可交换。想调整框内的画面，用下方选定的方式拖动。"
        case .tool(.freeCanvas): "左键拖动照片可以自由摆放。移动或缩放画布只改变查看范围，导出尺寸不变。"
        case .tool(.longStitch): "左键拖动照片调整顺序。鼠标滚轮和双指滚动可分别设置，捏合始终缩放。"
        case .export: "每种拼图都可以单独设置。导出前还能在编辑器里调整。"
        case .review: "确认后生效。以后可以在「设置 → 通用」重新打开向导。"
        }
    }
}

struct GuideSetupView: View {
    private let workspace: AppWorkspace?
    private let defaults: UserDefaults
    private let preferences: LongStitchPreferences
    private let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original: GuideSetup
    @State private var draft: GuideSetup
    @State private var path: [GuidePage]
    @State private var conflict: GuideSetup?
    @State private var problem: String?

    init(workspace: AppWorkspace? = nil, defaults: UserDefaults = .standard,
         preferences: LongStitchPreferences? = nil, onSave: @escaping () -> Void = {}) {
        let preferences = preferences ?? LongStitchPreferences.shared
        let initial = GuideSetup(defaults: defaults, long: preferences.settings)
        self.workspace = workspace
        self.defaults = defaults
        self.preferences = preferences
        self.onSave = onSave
        _original = State(initialValue: initial)
        _draft = State(initialValue: initial)
        _path = State(initialValue: [workspace.map(GuidePage.tool) ?? .device])
    }

    private var page: GuidePage { path.last ?? .device }
    private var step: Int { GuidePage.steps.firstIndex(of: page) ?? 0 }
    private var editingReview: Bool { path.dropLast().last == .review }
    private var invalidExport: Bool {
        AppWorkspace.allCases.contains { tool in
            let output = draft[tool].output
            return output != original[tool].output && output.validate().error != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Group {
                switch page {
                case .device:
                    deviceChoices
                case .tool(let tool):
                    GuideToolView(tool: $draft[tool], device: draft.device)
                case .export:
                    GuideExportView(draft: $draft, original: original, defaults: defaults)
                case .review:
                    review
                }
            }
            .id(page)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 24).padding(.bottom, 18)
            Divider()
            footer
        }
        .frame(width: 640, height: 520)
        .background(AppPalette.background)
        .foregroundStyle(AppPalette.text)
        .buttonStyle(.appSecondary)
        .textFieldStyle(.appRoundedBorder)
        .tint(AppPalette.accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("guide-setup")
        .alert("另一窗口也改了这些设置", isPresented: Binding(
            get: { conflict != nil }, set: { if !$0 { conflict = nil } }
        ), presenting: conflict) { latest in
            Button("继续编辑", role: .cancel) {}
            Button("重新载入") {
                let current = GuideSetup(defaults: defaults, long: preferences.settings)
                original = current
                draft = current
            }
            Button("使用我的修改", role: .destructive) { save(overriding: latest) }
        } message: { _ in
            Text("重新载入会舍弃本次选择。使用你的修改会覆盖冲突项，其他设置仍会保留。")
        }
        .alert("请先检查导出设置", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        ), presenting: problem) { _ in Button("好") {} } message: { Text($0) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label(workspace == nil ? "操作设置向导" : "试用与设置", systemImage: "slider.horizontal.3")
                    .font(.callout.weight(.medium))
                Spacer()
                if workspace == nil {
                    HStack(spacing: 4) {
                        ForEach(GuidePage.steps.indices, id: \.self) { index in
                            Capsule().fill(index <= step ? AppPalette.accent : AppPalette.border)
                                .frame(width: 18, height: 4)
                        }
                    }.accessibilityHidden(true)
                    Text("\(step + 1) / \(GuidePage.steps.count)").monospacedDigit().font(.caption)
                        .accessibilityLabel("第 \(step + 1) 步，共 \(GuidePage.steps.count) 步")
                }
            }
            .foregroundStyle(AppPalette.secondaryText)
            Text(page.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(page.subtitle).settingsNote()
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("取消") { dismiss() }
                .buttonStyle(.appToolbar)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("guide-cancel")
            Spacer()
            if path.count > 1 && !editingReview {
                Button("上一步") { path.removeLast() }
                    .accessibilityIdentifier("guide-back")
            }
            if page == .device {
                Button("快速确认") { path.append(invalidExport ? .export : .review) }
                    .help("跳过试用，直接核对操作和当前导出设置")
                    .accessibilityIdentifier("guide-quick")
            }
            if workspace != nil || page == .review {
                Button(workspace == nil ? "保存并开始使用" : "保存设置") { save() }
                    .buttonStyle(.appPrimary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guide-save")
            } else {
                Button(editingReview ? "返回确认" : page == .device ? "逐个试用" : page == .export ? "核对设置" : "下一步") {
                    if editingReview { path.removeLast() }
                    else { path.append(GuidePage.steps[step + 1]) }
                }
                .buttonStyle(.appPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(page == .export && invalidExport)
                .accessibilityIdentifier("guide-next")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(AppPalette.surface)
    }

    private var deviceChoices: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ForEach(GuideDevice.allCases, id: \.self) { device in
                    let selected = draft.recommendedDevice == device
                    Button {
                        draft.recommend(device)
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: device.symbol)
                                    .font(.system(size: 28, weight: .medium))
                                    .frame(height: 36)
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(selected ? Color.accentColor : AppPalette.border)
                            }
                            .foregroundStyle(selected ? Color.accentColor : AppPalette.secondaryText)
                            Text(device.title).font(.title3.weight(.semibold))
                            Text(device.reason).foregroundStyle(AppPalette.secondaryText)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, minHeight: 158, alignment: .topLeading)
                        .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? AppPalette.accent : AppPalette.border, lineWidth: selected ? 2 : 1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("guide-device-\(device.rawValue)")
                }
            }
            SettingsCard {
                HStack {
                    Label(draft.recommendedDevice.map { "\($0.title)推荐用法" } ?? "自定义操作", systemImage: "lightbulb")
                        .font(.headline)
                    Spacer()
                    Button("沿用原有操作") { draft.restoreControls(from: original) }
                        .buttonStyle(SettingsLink())
                        .disabled(draft.hasSameControls(as: original))
                }
                Text(recommendation).settingsNote()
            }
            Text("确认保存前，原来的操作和导出设置保持不变。")
                .font(.callout).foregroundStyle(AppPalette.secondaryText)
        }
    }

    private var recommendation: String {
        switch draft.recommendedDevice {
        case .mouse: "标准拼图和自由画布用滚轮缩放。长图拼接用滚轮平移，按住右键再滚动可缩放。"
        case .trackpad: "按住空格拖动就能调整取景。在自由画布和长图中，双指滚动平移，捏合看细节。"
        case nil: "每种工具都可以用不同的操作。选择「逐个试用」体验你目前的设置。"
        }
    }

    private var review: some View {
        VStack(spacing: 12) {
            SettingsCard {
                ForEach(AppWorkspace.allCases) { tool in
                    if tool != .gridCollage { Divider() }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: tool.systemImage).frame(width: 17).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 12) {
                                Text(tool.title).font(.headline)
                                Text(draft[tool].output.summary).font(.callout).foregroundStyle(AppPalette.secondaryText)
                            }
                            Text(draft[tool].actions).settingsNote()
                            if !draft[tool].additionalChoices.isEmpty {
                                Text(draft[tool].additionalChoices).settingsNote()
                            }
                        }
                        Spacer(minLength: 0)
                        Button("调整") { path.append(.tool(tool)) }.buttonStyle(SettingsLink())
                            .accessibilityLabel("调整\(tool.title)操作")
                    }
                }
            }
            SettingsCard {
                HStack(spacing: 12) {
                    Image(systemName: "folder").frame(width: 17).foregroundStyle(Color.accentColor)
                    Text("导出位置").font(.headline)
                    Text(draft.fixedFolder.isEmpty ? "跟随上次导出" : (draft.fixedFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(draft.fixedFolder)
                        .foregroundStyle(AppPalette.secondaryText)
                    Spacer(minLength: 0)
                    Button("调整导出设置") { path.append(.export) }.buttonStyle(SettingsLink())
                }
            }
        }
    }

    private func save(overriding confirmed: GuideSetup? = nil) {
        do {
            let current = GuideSetup(defaults: defaults, long: preferences.settings)
            try draft.save(from: original, defaults: defaults, preferences: preferences,
                           replacingConflicts: confirmed == current)
            dismiss()
            onSave()
        } catch GuideSaveError.conflict {
            conflict = GuideSetup(defaults: defaults, long: preferences.settings)
        } catch GuideSaveError.invalidExport(let tool, let error) {
            if page != .export { path.append(.export) }
            problem = "\(tool.title) · \(error)"
        } catch {
            if page != .export { path.append(.export) }
            problem = "导出文件夹不可用，请另选一个可写入的文件夹，或改为跟随上次导出。"
        }
    }
}
