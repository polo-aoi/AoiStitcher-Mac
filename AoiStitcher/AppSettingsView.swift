import SwiftUI
import AppKit

enum AppSettingsPage: String, CaseIterable, Identifiable {
    case general = "通用", export = "导出", controls = "操作与快捷键", storage = "存储管理"

    var id: Self { self }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .export: "square.and.arrow.up"
        case .controls: "keyboard"
        case .storage: "folder"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "设置外观、新手引导、分组提示和顶部工具顺序。"
        case .export: "每种拼图单独保存，编辑器中的导出设置会同步更新。"
        case .controls: "在下方直接修改会立即生效。也可以先试用，再保存。"
        case .storage: "查看各个资料库的占用空间，管理预览缓存。"
        }
    }
}

struct SettingsCard<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border.opacity(0.8)) }
    }
}

extension View {
    func settingsNote() -> some View {
        font(.callout).foregroundStyle(AppPalette.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsLink: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled
                ? (colorScheme == .dark ? Color(red: 0.50, green: 0.72, blue: 1) : AppPalette.accent)
                : AppPalette.secondaryText)
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.55)
    }
}

struct SettingsToggle: View {
    let title: String
    @Binding var value: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $value).toggleStyle(.appSwitch)
        }.accessibilityElement(children: .combine)
    }
}

struct AppSettingsView: View {
    let activeProjectRoot: URL
    let defaults: UserDefaults
    private let suppliedPapers: PaperLibraryStore?
    @ObservedObject private var preferences: LongStitchPreferences
    @AppStorage("colorSchemeStyle") private var theme = AppPreferences.defaultTheme
    @Environment(\.openWindow) private var openWindow
    @State private var page: AppSettingsPage
    @State private var workspace: AppWorkspace
    @State private var exportChanged = false
    @State private var exportFormID = UUID()
    @State private var pendingNavigation: Navigation?
    @State private var showingResetConfirmation = false

    private struct Navigation: Identifiable {
        let id = UUID()
        var page: AppSettingsPage
        var workspace: AppWorkspace
    }

    init(activeProjectRoot: URL, defaults: UserDefaults = .standard,
         preferences: LongStitchPreferences? = nil, papers: PaperLibraryStore? = nil,
         initialPage: AppSettingsPage = .general, initialWorkspace: AppWorkspace = .gridCollage) {
        self.activeProjectRoot = activeProjectRoot
        self.defaults = defaults
        self.preferences = preferences ?? LongStitchPreferences.shared
        self.suppliedPapers = papers
        _page = State(initialValue: initialPage)
        _workspace = State(initialValue: initialWorkspace)
        _theme = AppStorage(wrappedValue: AppPreferences.defaultTheme, "colorSchemeStyle", store: defaults)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(page.rawValue).font(.title2.weight(.semibold))
                    Text(page.subtitle).settingsNote()
                    if page == .export || page == .controls {
                        AppSegmentedPicker("拼图工具", selection: Binding(
                            get: { workspace }, set: { navigate(to: page, workspace: $0) }),
                            options: AppWorkspace.allCases.map { AppSegment($0.title, value: $0, systemImage: $0.systemImage) })
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
                ScrollView {
                    detail
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24).padding(.bottom, page == .general ? 16 : 24)
                        .projectOverlayScrollbars(verticalThumbStyle: .materialSidebar)
                }
                .id(page.rawValue + workspace.rawValue)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 704, height: 574)
        .background {
            WindowCloseGuard(role: .settings(hasDraft: exportChanged, discard: {
                exportChanged = false
                exportFormID = UUID()
            })).frame(width: 0, height: 0)
        }
        .background(AppPalette.background)
        .foregroundStyle(AppPalette.text)
        .preferredColorScheme(AppPalette.preferredScheme(theme))
        .defaultAppStorage(defaults)
        .alert(item: $pendingNavigation) { next in
            Alert(title: Text("放弃未保存的导出修改？"),
                  message: Text("将继续使用上次保存的\(workspace.title)导出设置。"),
                  primaryButton: .cancel(Text("继续编辑")),
                  secondaryButton: .destructive(Text("放弃修改")) {
                      exportChanged = false
                      page = next.page
                      workspace = next.workspace
                  })
        }
        .alert("恢复全部偏好设置？", isPresented: $showingResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) {
                LongStitchNumericEditing.discardDrafts()
                AppPreferences.restoreDefaults(in: defaults)
                preferences.restorePreferenceDefaults()
            }
        } message: {
            Text("将重置外观、新手引导、照片分组偏好、工具顺序、操作、导出参数和最近使用的文件夹。项目、照片、纸张、水印及长图排列和留白均会保留。")
        }
    }

    private func navigate(to destination: AppSettingsPage, workspace tool: AppWorkspace) {
        guard destination != page || tool != workspace else { return }
        if page == .export && exportChanged {
            pendingNavigation = Navigation(page: destination, workspace: tool)
        } else {
            page = destination
            workspace = tool
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置").font(.title2.weight(.semibold))
                .padding(.horizontal, 10).padding(.bottom, 14)
            ForEach(AppSettingsPage.allCases) { item in
                let selected = item == page
                Button { navigate(to: item, workspace: workspace) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon).frame(width: 20)
                        Text(item.rawValue).font(.body.weight(selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? .white : AppPalette.text)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .background(selected ? AppPalette.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            Divider().padding(.bottom, 8)
            Button { openWindow(id: "about") } label: {
                Label("关于 AoiStitcher", systemImage: "info.circle")
            }
        }
        .buttonStyle(.appToolbar)
        .padding(.horizontal, 12).padding(.top, 24).padding(.bottom, 15)
        .frame(width: 172)
        .background(AppPalette.surface)
    }

    @ViewBuilder private var detail: some View {
        switch page {
        case .general:
            GeneralSettingsView(theme: $theme, defaults: defaults, preferences: preferences,
                                resetAll: { showingResetConfirmation = true })
        case .export:
            VStack(spacing: 16) {
                SettingsCard {
                    ExportSettingsView(workspace: workspace, defaults: defaults, preferences: preferences,
                                       onEditingChanged: { exportChanged = $0 })
                        .id(exportFormID)
                }
                ExportFolderSettingsView(defaults: defaults)
            }
        case .controls:
            InteractionSettingsView(workspace: workspace, preferences: preferences, defaults: defaults)
        case .storage:
            StorageSettingsView(activeProjectRoot: activeProjectRoot, defaults: defaults,
                                papers: suppliedPapers ?? .shared, watermarks: preferences.library)
        }
    }
}

private struct GeneralSettingsView: View {
    @Binding var theme: Int
    let defaults: UserDefaults
    let preferences: LongStitchPreferences
    let resetAll: () -> Void
    @State private var showingSetup = false
    @State private var showingGroupingHelp = false
    @AppStorage(AppPreferences.workspaceOrderKey) private var storedWorkspaceOrder = ""
    @AppStorage(AppPreferences.skipGroupingPromptKey) private var skipGroupingPrompt = false
    @AppStorage(AppPreferences.quickGroupPlacementKey) private var quickGroupPlacement = QuickGroupPlacement.defaultValue

    @AppStorage(AppPreferences.guideEnabledKey) private var guidesEnabled = true
    @AppStorage(AppPreferences.guideSeenKey) private var seenGuides = 0

    private var order: [AppWorkspace] { AppPreferences.workspaceOrder(from: storedWorkspaceOrder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard(spacing: 10) {
                HStack {
                    Text("外观").fontWeight(.medium)
                    Spacer()
                    AppSegmentedPicker("外观", selection: $theme, options: [
                        AppSegment("跟随系统", value: 0, systemImage: "circle.lefthalf.filled"),
                        AppSegment("浅色", value: 1, systemImage: "sun.max"),
                        AppSegment("深色", value: 2, systemImage: "moon")
                    ]).frame(width: 308)
                }
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("操作设置向导").fontWeight(.medium)
                        Text("试用鼠标和触控板操作，选择导出偏好。").settingsNote()
                    }
                    Spacer()
                    Button("打开向导…") { showingSetup = true }
                        .accessibilityIdentifier("guide-settings-open")
                }
                .sheet(isPresented: $showingSetup) {
                    GuideSetupView(defaults: defaults, preferences: preferences)
                }
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("新手引导")
                        Text("首页、项目素材和三种拼图各提示一次。").settingsNote()
                    }
                    Spacer()
                    Button("重新显示") {
                        seenGuides = 0
                        guidesEnabled = true
                    }
                    .buttonStyle(SettingsLink())
                    .disabled(guidesEnabled && seenGuides == 0)
                    .help("在首页、项目素材和各拼图工具中重新显示首次使用提示")
                    .accessibilityLabel("重新显示新手引导")
                    Toggle("新手引导", isOn: $guidesEnabled).toggleStyle(.appSwitch)
                }
                Divider()
                SettingsToggle(title: "发送未分组照片前询问是否创建照片组", value: Binding(
                    get: { !skipGroupingPrompt }, set: { skipGroupingPrompt = !$0 }
                ))
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 9) {
                            Text("快速拼组位置").fontWeight(.medium)
                            Button("建组方法") { showingGroupingHelp.toggle() }
                                .buttonStyle(SettingsLink())
                                .font(.callout)
                                .accessibilityIdentifier("grouping-help-open")
                                .popover(isPresented: $showingGroupingHelp, arrowEdge: .bottom) {
                                    ProjectGroupingHelp().defaultAppStorage(defaults)
                                }
                        }
                        Text("拖到两栏分隔线、按回车或点「拼一组」时生效。").settingsNote()
                    }
                    Spacer(minLength: 0)
                    AppSegmentedPicker("快速拼组位置", selection: $quickGroupPlacement, options: [
                        AppSegment(QuickGroupPlacement.top.title, value: .top, systemImage: QuickGroupPlacement.top.symbol),
                        AppSegment(QuickGroupPlacement.bottom.title, value: .bottom, systemImage: QuickGroupPlacement.bottom.symbol)
                    ])
                    .controlSize(.small)
                    .frame(width: 192)
                }
            }
            SettingsCard(spacing: 10) {
                HStack {
                    Text("顶部工具顺序").font(.headline)
                    Spacer()
                    Button("恢复默认顺序") { storedWorkspaceOrder = "" }
                        .buttonStyle(SettingsLink()).disabled(order == AppWorkspace.allCases)
                }
                Text("项目素材固定在首位。拖动下方工具或使用箭头排序。").settingsNote()
                List {
                    ForEach(order) { item in
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Label(item.title, systemImage: item.systemImage)
                            Spacer()
                            moveButton(item, by: -1)
                            moveButton(item, by: 1)
                        }
                        .buttonStyle(.borderless)
                        .listRowBackground(Color.clear)
                    }
                    .onMove { offsets, destination in
                        var next = order
                        next.move(fromOffsets: offsets, toOffset: destination)
                        storedWorkspaceOrder = AppPreferences.encodeWorkspaceOrder(next)
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 36)
                .frame(height: CGFloat(order.count) * 36 + 12)
                .scrollDisabled(true).accessibilityLabel("顶部工具顺序")
            }
            HStack {
                Button("恢复全部偏好设置…", action: resetAll)
                Spacer()
                Text("保留作品和素材").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func moveButton(_ item: AppWorkspace, by offset: Int) -> some View {
        Button {
            var next = order
            guard let index = next.firstIndex(of: item), next.indices.contains(index + offset) else { return }
            next.swapAt(index, index + offset)
            storedWorkspaceOrder = AppPreferences.encodeWorkspaceOrder(next)
        } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down").frame(width: 24, height: 22)
        }
        .disabled(item == (offset < 0 ? order.first : order.last))
        .opacity(item == (offset < 0 ? order.first : order.last) ? 0.28 : 1)
        .help(offset < 0 ? "上移" : "下移")
        .accessibilityLabel("将\(item.title)\(offset < 0 ? "上移" : "下移")")
    }
}

private struct ExportFolderSettingsView: View {
    let defaults: UserDefaults
    @AppStorage(AppPreferences.lastExportFolderKey) private var lastExportDir = ""
    @AppStorage(AppPreferences.fixedExportFolderKey) private var fixedFolder = ""
    @State private var folderError = false

    var body: some View {
        SettingsCard {
            HStack {
                Text("导出时默认打开").font(.headline)
                Spacer()
                Button("选择固定文件夹…", action: selectFolder)
                    .buttonStyle(SettingsLink())
            }
            let path = fixedFolder.isEmpty ? lastExportDir : fixedFolder
            HStack {
                if path.isEmpty {
                    Text("三种工具共用最近一次成功导出的文件夹。").settingsNote()
                } else {
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .font(.callout).foregroundStyle(AppPalette.secondaryText)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                    Spacer()
                    Button(fixedFolder.isEmpty ? "清除记录" : "跟随上次导出") {
                        defaults.removeObject(forKey: fixedFolder.isEmpty
                                              ? AppPreferences.lastExportFolderKey : AppPreferences.fixedExportFolderKey)
                    }.buttonStyle(SettingsLink())
                }
            }
            if !fixedFolder.isEmpty && AppPreferences.exportFolder(in: defaults)?.path != fixedFolder {
                Text("固定文件夹不可用，暂时使用其他可用位置。").settingsNote()
            }
        }
        .alert("无法写入此文件夹", isPresented: $folderError) {
            Button("好") {}
        } message: { Text("请选择可写入的文件夹。") }
    }

    private func selectFolder() {
        guard let url = ExportFolderChooser.choose(startingAt: AppPreferences.exportFolder(in: defaults)) else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { folderError = true; return }
        fixedFolder = url.standardizedFileURL.path
    }
}

enum ExportFolderChooser {
    static func choose(startingAt folder: URL?) -> URL? {
        let panel = AppFilePanels.open(title: "选择默认导出文件夹", prompt: "选择")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }
}
