import SwiftUI

/// Open at the current tool. Only the reference tab changes, never the editor.
struct ShortcutReferenceView: View {
    enum Section: String, CaseIterable {
        case projects = "项目素材", grid = "标准拼图", canvas = "自由画布", stitch = "长图拼接", crop = "裁剪与水印"

        init(_ workspace: AppWorkspace) {
            switch workspace {
            case .gridCollage: self = .grid
            case .freeCanvas: self = .canvas
            case .longStitch: self = .stitch
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var section: Section
    @ObservedObject private var preferences: LongStitchPreferences
    private let defaults: UserDefaults

    init(workspace: AppWorkspace, preferences: LongStitchPreferences, defaults: UserDefaults) {
        _section = State(initialValue: Section(workspace))
        self.preferences = preferences
        self.defaults = defaults
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("快捷键说明", systemImage: "keyboard").font(.title2.weight(.semibold))
                Spacer()
                Text("⌘ ,  打开设置").settingsNote()
            }
            AppSegmentedPicker("查看快捷键", selection: $section,
                               options: Section.allCases.map { AppSegment($0.rawValue, value: $0) })
            ScrollView {
                SettingsCard(spacing: 10) {
                    switch section {
                    case .projects: projects
                    case .grid:
                        row("添加照片", "⌘ O")
                        row("选中照片", "单击")
                        row("交换照片", "左键拖到另一格")
                        row("调整框内取景", input(.gridCollage).drag)
                        row("缩放选中的照片", "滚轮或捏合")
                        row("取消拖动", "Esc")
                    case .canvas: canvas
                    case .stitch: stitch
                    case .crop: crop
                    }
                }
                .projectOverlayScrollbars(verticalThumbStyle: .materialSidebar)
            }
            .id(section)
            HStack {
                Text("先点一下要操作的区域。输入文字时，快捷键由输入框处理。").settingsNote()
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.appPrimary)
            }
        }
        .onExitCommand { dismiss() }
        .padding(22)
        .frame(width: 620, height: 510)
        .background(AppPalette.background)
        .foregroundStyle(AppPalette.text)
    }

    private func input(_ workspace: AppWorkspace) -> CanvasInteractionSettings {
        GuideTool(workspace, defaults: defaults, long: preferences.settings).input
    }

    private func row(_ action: String, _ keys: String, highlight: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(action)
            Spacer(minLength: 8)
            Text(keys)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(highlight ? Color.accentColor : AppPalette.text)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(highlight ? Color.accentColor.opacity(0.10) : AppPalette.background,
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var projects: some View {
        row("在首页新建项目", "⌘ N")
        row("导入照片或文件夹", "⌘ I")
        row("全选", "⌘ A")
        row("多选照片", "⌘ 或 Shift + 单击")
        row("拼一组", "回车")
        row("打开或关闭原图预览", "空格")
        row("切换照片", "← → ↑ ↓")
        row("发送到标准拼图、自由画布、长图拼接", "1、2、3")
        row("组内移回素材，未分组时从项目移除", "Delete")
        row("撤销", "⌘ Z")
        row("关闭预览或取消选择", "Esc")
    }

    @ViewBuilder private func navigation(_ workspace: AppWorkspace) -> some View {
        let settings = input(workspace)
        row("适合窗口并居中", "Q", highlight: true)
        row("平移画布", settings.drag)
        row("鼠标滚轮", settings.wheelBehavior.title)
        if workspace == .longStitch && settings.wheelBehavior == .pan {
            row("临时缩放，松开右键恢复平移", CanvasInteractionSettings.stitchZoomShortcut, highlight: true)
        }
        row("触控板双指滚动", settings.gestureBehavior.title)
        row("缩放画布", "双指捏合")
    }

    @ViewBuilder private var stitch: some View {
        navigation(.longStitch)
        Divider()
        row("调整照片顺序", "左键拖动照片")
        row("移动或缩放水印", "拖动水印或四角")
        row("取消拖动或取消选中水印", "Esc")
    }

    @ViewBuilder private var canvas: some View {
        navigation(.freeCanvas)
        Divider()
        row("复制选中图层", "⌘ D")
        row("删除选中图层", "Delete")
        row("移动图层，按住 Shift 每次移动 10 个单位", "方向键")
        row("移动时暂时关闭居中吸附", "拖动中按住 ⌥")
        row("取消拖动或取消选择", "Esc")
        transforms
        Divider()
        Text("选中图层列表中的一行后").font(.headline)
        row("打开图层操作菜单", "⌘ I")
        row("调整图层顺序", "⌥ ↑ / ⌥ ↓")
    }

    @ViewBuilder private var crop: some View {
        row("适合窗口并居中", "Q", highlight: true)
        row("平移视图", "按住空格或 ⌥ 拖动")
        row("缩放视图", "⌥ + 滚轮")
        row("移动裁剪框", "⌘ + 框内拖动")
        row("移动裁剪框或水印，按住 Shift 加快", "方向键")
        row("删除选中的水印", "Delete")
        transforms
        row("应用照片裁剪", "回车")
        row("取消或从水印库返回编辑", "Esc")
    }

    @ViewBuilder private var transforms: some View {
        row("等比缩放", "Shift + 拖动缩放手柄")
        row("按 15° 步进旋转", "Shift + 旋转")
        row("撤销 / 重做", "⌘ Z / ⇧ ⌘ Z")
    }
}
