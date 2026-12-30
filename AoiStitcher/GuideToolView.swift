import SwiftUI

struct GuideToolView: View {
    @Binding var tool: GuideTool
    let device: GuideDevice
    @State private var moreOptions = false

    private var workspace: AppWorkspace { tool.workspace }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(moreOptions ? "更多选项" : "操作方式").font(.headline)
                    Spacer()
                    if workspace != .gridCollage {
                        Button(moreOptions ? "返回操作" : "更多选项") { moreOptions.toggle() }
                            .buttonStyle(SettingsLink())
                    }
                }
                if moreOptions {
                    extraOptions
                } else {
                    mainOptions
                }
                Spacer(minLength: 0)
                Divider()
                HStack(spacing: 8) {
                    ForEach(GuideDevice.allCases, id: \.self) { choice in
                        let selected = tool.recommendedDevice == choice
                        Button {
                            tool.recommend(choice)
                            moreOptions = false
                        } label: {
                            Label("\(choice.title)推荐", systemImage: selected ? "checkmark" : choice.symbol)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(selected ? .appPrimary : .appSecondary)
                        .help("应用推荐的拖动和滚动方式，保留其他选项")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("guide-recommend-\(choice.rawValue)")
                    }
                }
            }
            .controlSize(.small)
            .padding(16)
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border).allowsHitTesting(false) }

            GuidePractice(tool: tool)
        }
    }

    @ViewBuilder private var mainOptions: some View {
        let panLabel = workspace == .gridCollage ? "框内移动照片" : "拖动画布"
        HStack {
            Text(panLabel)
            Spacer()
            if tool.input.panMode == .keyboard {
                Text("按住").font(.callout).foregroundStyle(AppPalette.secondaryText)
                Picker("按住按键", selection: $tool.input.panKey) {
                    ForEach(LongStitchPanKey.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 124).accessibilityLabel("按住按键")
            }
        }
        AppSegmentedPicker(panLabel, selection: $tool.input.panMode, options: [
            AppSegment("右键拖动", value: .rightMouse),
            AppSegment("按键 + 左键", value: .keyboard)
        ])
        if workspace == .gridCollage {
            Divider()
            Label("左键拖到另一格，交换照片", systemImage: "arrow.left.arrow.right")
            Label("滚动滚轮或捏合，缩放照片", systemImage: "plus.magnifyingglass")
        } else {
            scrollRow("鼠标滚轮", value: $tool.input.wheelBehavior)
            scrollRow("双指滚动", value: $tool.input.gestureBehavior)
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "lightbulb").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(recommendation).settingsNote().lineSpacing(2)
        }
        .padding(.top, 2)
    }

    private func scrollRow(_ title: String, value: Binding<CanvasScrollBehavior>) -> some View {
        HStack {
            Text(title)
            Spacer()
            AppSegmentedPicker(title, selection: value, options: [
                AppSegment("缩放", value: .zoom), AppSegment("平移", value: .pan)
            ]).frame(width: 158)
        }
    }

    @ViewBuilder private var extraOptions: some View {
        let canScrollZoom = workspace == .longStitch || tool.input.wheelBehavior == .zoom || tool.input.gestureBehavior == .zoom
        Group {
            HStack {
                Text("缩放灵敏度")
                Spacer()
                Text(String(format: "%.2f×", tool.input.zoomSensitivity)).monospacedDigit()
            }
            AppSlider(value: $tool.input.zoomSensitivity, in: 0.25...3, step: 0.05)
                .accessibilityLabel("缩放灵敏度")
            SettingsToggle(title: CanvasScrollBehavior.reverseLabel(wheel: tool.input.wheelBehavior,
                                                                    gesture: tool.input.gestureBehavior, in: workspace),
                           value: $tool.input.reverseZoom)
        }.disabled(!canScrollZoom)
        if !canScrollZoom {
            Text("将滚轮或双指滚动设为缩放，即可调整灵敏度和方向。").settingsNote()
        }
        if workspace == .freeCanvas {
            Divider()
            Text("新纸张适配")
            AppSegmentedPicker("新纸张适配", selection: $tool.placement,
                               options: CanvasPaperPlacement.allCases.map { AppSegment($0.title, value: $0) })
            Text("完整适配保留整张纸，铺满画布可能裁切边缘。").settingsNote()
        } else if canScrollZoom {
            Text("建议从 1 倍开始。调低可以更精细地缩放，调高可以更快地查看细节。").settingsNote()
        }
    }

    private var recommendation: String {
        let suggested = tool.recommendedDevice ?? device
        switch workspace {
        case .gridCollage:
            return suggested == .mouse
                ? "推荐用右键调整取景，左键换图。两个动作分开，不容易误换照片。"
                : "推荐按住空格再拖动。这样能调整取景，也不用在触控板上按右键。"
        case .freeCanvas:
            if tool.recommendedDevice == nil { return "左键拖动照片可以调整位置。平移和缩放画布只改变查看范围。" }
            return suggested == .mouse
                ? "推荐右键平移、滚轮缩放，左键就能专心摆放照片。"
                : "推荐双指滚动平移、捏合缩放，浏览时不会挪动照片。"
        case .longStitch:
            return tool.input.wheelBehavior == .pan
                ? "按住右键，再拨动滚轮可缩放。松开右键恢复平移。"
                : "左键拖动照片调整顺序。点「适合窗口」可让长图回到中央。"
        }
    }
}

struct GuideExportView: View {
    @Binding var draft: GuideSetup
    let original: GuideSetup
    let defaults: UserDefaults
    @State private var folderError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    Text("尺寸与格式").font(.headline)
                    Spacer()
                    Button("填入推荐值") {
                        for tool in AppWorkspace.allCases { draft[tool].output = .standard(for: tool) }
                    }
                    .buttonStyle(SettingsLink())
                    .disabled(AppWorkspace.allCases.allSatisfy { draft[$0].output == .standard(for: $0) })
                    .help("标准拼图短边 3000 px · JPEG，自由画布短边 2560 px · PNG，长图拼接短边 1440 px · PNG")
                }
                ForEach(AppWorkspace.allCases) { tool in
                    exportRow(tool, output: $draft[tool].output)
                }
                if let tool = AppWorkspace.allCases.first(where: {
                    draft[$0].output != original[$0].output && draft[$0].output.validate().error != nil
                }), let error = draft[tool].output.validate().error {
                    Text("\(tool.title) · \(error)").font(.callout).foregroundStyle(AppPalette.danger)
                } else {
                    Text("推荐短边尺寸为标准拼图 3000 px、自由画布 2560 px、长图 1440 px。照片选 JPEG 更省空间，含文字或细线的图片选 PNG 能保留细节。")
                        .settingsNote()
                }
            }
            SettingsCard {
                HStack {
                    Text("默认导出位置").font(.headline)
                    Spacer()
                    if !draft.fixedFolder.isEmpty {
                        Button("跟随上次导出") { draft.fixedFolder = "" }.buttonStyle(SettingsLink())
                    }
                    Button("选择文件夹…", action: chooseFolder)
                }
                Text(draft.fixedFolder.isEmpty ? "跟随上次成功导出的位置，每次保存时都可以改选。"
                     : (draft.fixedFolder as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(AppPalette.secondaryText)
                    .lineLimit(1).truncationMode(.middle).help(draft.fixedFolder)
            }
        }
        .controlSize(.small)
        .alert("无法写入此文件夹", isPresented: $folderError) {
            Button("好") {}
        } message: { Text("请选择可写入的文件夹。") }
    }

    private func exportRow(_ tool: AppWorkspace, output: Binding<ExportDraft>) -> some View {
        HStack(spacing: 9) {
            Label(tool.title, systemImage: tool.systemImage).frame(width: 96, alignment: .leading)
            AppSegmentedPicker("\(tool.title)尺寸基准", selection: output.edge,
                               options: ExportEdge.allCases.map { AppSegment($0.title, value: $0) })
                .frame(width: 138)
            TextField(ExportDraft.standard(for: tool).pixels, text: output.pixels)
                .multilineTextAlignment(.trailing)
                .frame(width: 76)
                .accessibilityLabel("\(tool.title)\(output.wrappedValue.edge.title)像素")
            Text("px").foregroundStyle(AppPalette.secondaryText)
            Spacer(minLength: 0)
            AppSegmentedPicker("\(tool.title)图片格式", selection: output.png, options: [
                AppSegment("PNG", value: true), AppSegment("JPEG", value: false)
            ]).frame(width: 150)
        }
    }

    private func chooseFolder() {
        let folder = draft.fixedFolder.isEmpty ? AppPreferences.exportFolder(in: defaults)
            : URL(fileURLWithPath: draft.fixedFolder, isDirectory: true)
        guard let url = ExportFolderChooser.choose(startingAt: folder) else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { folderError = true; return }
        draft.fixedFolder = url.standardizedFileURL.path
    }
}
