import SwiftUI

/// Each bit represents one independently visited place, regardless of the order
/// in which the user opens the tools. Keep these values stable across releases.
enum FirstUseTip: Int, CaseIterable {
    case welcome = 1, materials = 2, grid = 4, canvas = 8, stitch = 16

    var workspace: AppWorkspace? {
        switch self {
        case .welcome, .materials: nil
        case .grid: .gridCollage
        case .canvas: .freeCanvas
        case .stitch: .longStitch
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .welcome: "欢迎使用 AoiStitcher"
        case .materials: "选片与建组"
        case .grid: "用模板快速排版"
        case .canvas: "自由摆放照片"
        case .stitch: "调整长图顺序"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .welcome: "挑好照片了？直接拖到右上方的拼图按钮就能开始。想先选片或分组？把文件夹拖到左上方，创建图片项目。"
        case .materials: "按住 ⌘ 点选多张照片，按空格预览。"
        case .grid: "在右侧选模板。左键拖到另一格交换照片，拖动分割线调整格子大小。"
        case .canvas: "拖动四角缩放照片，拖动上方圆点旋转。右栏的「快捷排版」能让照片整齐排列。"
        case .stitch: "左键拖动照片调整顺序。在右侧切换横向或纵向拼接，调整间距和留白。"
        }
    }

    func shouldShow(enabled: Bool, seen: Int?) -> Bool {
        guard enabled, let seen else { return false }
        return seen & rawValue == 0
    }
}

/// Insert only the currently relevant guide. Unlike a modal sheet this leaves
/// the real drop targets, navigation, editing shortcuts and export buttons live.
struct FirstUseGuide: View {
    let tip: FirstUseTip
    @AppStorage(AppPreferences.guideEnabledKey) private var enabled = true
    @AppStorage(AppPreferences.guideSeenKey) private var seen: Int?
    @State private var presented = false
    @State private var showingSetup = false
    @State private var actions = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isDraggingProjectPhotos) private var draggingPhotos

    var body: some View {
        let available = tip != .materials || !draggingPhotos
        let pending = available && tip.shouldShow(enabled: enabled, seen: seen)
        ZStack {
            if enabled && presented {
                FirstUseCard(tip: tip, actions: actions, setup: { showingSetup = true },
                             dismiss: { presented = false }, skip: {
                    presented = false
                    enabled = false
                })
                .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification,
                                                                object: UserDefaults.standard)) { _ in
                    if let tool = tip.workspace, tool != .longStitch {
                        actions = GuideTool(tool, defaults: .standard, long: LongStitchSettings()).actions
                    }
                }
                .onReceive(LongStitchPreferences.shared.$settings) { settings in
                    if tip.workspace == .longStitch {
                        actions = GuideTool(.longStitch, defaults: .standard, long: settings).actions
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: presented)
        .task(id: pending) {
            guard pending else { return }
            // Don't consume a tip for a transient state while switching pages
            // or dismissing an import sheet.
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard !Task.isCancelled, tip.shouldShow(enabled: enabled, seen: seen) else { return }
            if let workspace = tip.workspace {
                actions = GuideTool(workspace, defaults: .standard, long: LongStitchPreferences.shared.settings).actions
            }
            presented = true
            seen = (seen ?? 0) | tip.rawValue
        }
        .onChange(of: enabled) { _, value in if !value { presented = false } }
        .sheet(isPresented: $showingSetup) {
            GuideSetupView(workspace: tip.workspace) { presented = false }
        }
    }
}

struct FirstUseCard: View {
    let tip: FirstUseTip
    let actions: String
    let setup: () -> Void
    let dismiss: () -> Void
    let skip: () -> Void

    var body: some View {
        let welcome = tip == .welcome
        VStack(alignment: .leading, spacing: welcome ? 11 : 9) {
            HStack(spacing: 9) {
                Image(systemName: tip.workspace?.systemImage ?? (welcome ? "hand.wave" : "photo.on.rectangle.angled"))
                    .font(.system(size: welcome ? 18 : 14, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(tip.title).font(welcome ? .title3.weight(.semibold) : .headline)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(tip.detail)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if welcome {
                VStack(alignment: .leading, spacing: 9) {
                    tool(.gridCollage, "套用模板，最多拼 16 张")
                    tool(.freeCanvas, "自由摆放、叠放或旋转照片")
                    tool(.longStitch, "把照片横向或纵向接成长图")
                }
                note("hand.draw", "想先试试手感？可以用示例图练习鼠标或触控板操作。")
            } else if tip == .materials {
                ProjectGroupingGuideSteps()
            } else {
                note("hand.draw", "\(actions)")
                note("square.and.arrow.up", "点导出按钮旁的设置调整尺寸。离开前记得导出，排版不会自动保存。")
            }
            Divider()
            HStack {
                Button(welcome ? "跳过全部引导" : "跳过全部", action: skip)
                    .buttonStyle(.plain).font(.callout)
                    .foregroundStyle(AppPalette.secondaryText)
                    .help("可在「设置 → 通用」重新显示新手引导")
                    .accessibilityLabel("跳过全部引导")
                    .accessibilityIdentifier("first-use-skip")
                Spacer()
                Button(welcome ? "暂不设置" : "知道了", action: dismiss)
                    .buttonStyle(tip == .materials ? .appPrimary : .appSecondary)
                    .controlSize(welcome ? .regular : .small)
                    .help(welcome ? "保留现有设置，首次进入各工具时仍会显示提示" : "关闭这条提示")
                    .accessibilityIdentifier("first-use-dismiss")
                if tip != .materials {
                    Button(welcome ? "选择操作习惯…" : "试用与设置…", action: setup)
                        .buttonStyle(.appPrimary)
                        .controlSize(welcome ? .regular : .small)
                        .accessibilityIdentifier("first-use-setup")
                }
            }
        }
        .font(.body)
        .foregroundStyle(AppPalette.text)
        .padding(welcome ? 20 : 16)
        .frame(width: welcome ? 450 : (tip == .materials ? 312 : EditorStyle.sidebarWidth - 16))
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AppPalette.surface)
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AppPalette.border).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("first-use-\(tip.rawValue)")
    }

    private func tool(_ workspace: AppWorkspace, _ detail: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Image(systemName: workspace.systemImage).frame(width: 18).accessibilityHidden(true)
            Text(workspace.title).fontWeight(.medium)
            Text(detail).foregroundStyle(AppPalette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(AppPalette.secondaryText)
    }
}

/// Manual help stays available after onboarding has been read or disabled.
struct ProjectGroupingHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("建组方法").font(.headline).accessibilityAddTraits(.isHeader)
            Text(FirstUseTip.materials.detail)
                .font(.callout)
                .foregroundStyle(AppPalette.secondaryText)
            ProjectGroupingGuideSteps()
        }
        .foregroundStyle(AppPalette.text)
        .lineLimit(nil)
        .frame(width: 280, alignment: .leading)
        .padding(16)
    }
}

/// The three diagrams mirror the divider, insertion line and highlighted row.
struct ProjectGroupingGuideSteps: View {
    @AppStorage(AppPreferences.quickGroupPlacementKey) private var placement = QuickGroupPlacement.defaultValue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            step(.divider, "快速拼组", "拖到两栏分隔线，竖线亮起时松手。\n也可按回车或点「拼一组」。")
            step(.gap, "组间插入", "拖到两组之间，在横线处松手建组。")
            step(.row, "加入已有组", "拖入右侧照片组，边框亮起时松手。")
        }
        .font(.callout)
    }

    private enum Destination { case divider, gap, row }

    private func step(_ destination: Destination, _ title: LocalizedStringKey,
                      _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            diagram(destination)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title).fontWeight(.semibold).foregroundStyle(AppPalette.text)
                    if destination == .divider {
                        Label("新组放在\(placement.title)", systemImage: placement.symbol)
                            .font(.caption)
                            .foregroundStyle(AppPalette.secondaryText)
                    }
                }
                Text(detail).foregroundStyle(AppPalette.secondaryText)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func diagram(_ destination: Destination) -> some View {
        let neutral = AppPalette.secondaryText.opacity(0.24)
        let tile = RoundedRectangle(cornerRadius: 2, style: .continuous)
        return HStack(spacing: 3) {
            tile.fill(neutral).frame(width: 12)
            Capsule()
                .fill(destination == .divider ? AppPalette.accent : neutral)
                .frame(width: 2)
            VStack(spacing: 4) {
                tile.fill(neutral)
                tile.fill(destination == .row ? AppPalette.accent.opacity(0.12) : neutral)
                    .overlay {
                        if destination == .row {
                            tile.strokeBorder(AppPalette.accent, lineWidth: 1.5)
                        }
                    }
            }
            .frame(width: 17)
            .overlay {
                if destination == .gap {
                    Capsule().fill(AppPalette.accent).frame(height: 2)
                }
            }
        }
        .frame(height: 24)
    }
}
