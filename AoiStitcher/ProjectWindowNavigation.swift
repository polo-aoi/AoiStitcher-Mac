import SwiftUI

/// App-owned controls share the native draggable title bar. AppKit handles the
/// traffic lights and centers the principal item against the whole window.
struct ProjectWindowNavigation: ToolbarContent {
    var selectedWorkspace: String?
    var workspaces: [AppWorkspace]
    var homeEnabled: Bool
    var navigationEnabled = true
    var showsProjectMaterials = true
    var materialSelectionCount = 0
    var onHome: () -> Void
    var onSelectWorkspace: (String) -> Void
    var onSettings: () -> Void = {}

    var segments: [AppSegment<String>] {
        (showsProjectMaterials
         ? [AppSegment("项目素材", value: "library", systemImage: "square.grid.3x3")]
         : []) + workspaces.map {
            AppSegment($0.title, value: $0.rawValue, systemImage: $0.systemImage)
         }
    }

    var selectionHint: String {
        selectedWorkspace == "library" && materialSelectionCount > 0 && navigationEnabled
            ? "已选 \(materialSelectionCount) 张照片，切换工具后会在素材栏定位所选照片。"
            : "切换项目素材或拼图方式。"
    }

    var workspaceBinding: Binding<String> {
        Binding(get: { selectedWorkspace ?? "" }, set: requestWorkspace)
    }

    func requestHome() {
        guard homeEnabled else { return }
        onHome()
    }

    func requestWorkspace(_ id: String) {
        guard navigationEnabled, selectedWorkspace != nil,
              segments.contains(where: { $0.value == id }) else { return }
        // Navigation never changes the contents of a canvas.
        onSelectWorkspace(id)
    }

    private var workspacePicker: some View {
        AppSegmentedPicker("工作区", selection: workspaceBinding, options: segments)
            .controlSize(.small)
            .disabled(!navigationEnabled)
            .frame(width: CGFloat(segments.count) * 116 + 8)
            .help(selectionHint)
            .accessibilityHint(selectionHint)
    }

    var body: some ToolbarContent {
        // A second system background would surround the app's existing controls.
        if #available(macOS 26.0, *) {
            items.sharedBackgroundVisibility(.hidden)
        } else {
            items
        }
    }

    @ToolbarContentBuilder private var items: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: requestHome) {
                Image(systemName: selectedWorkspace == nil ? "house.fill" : "house")
                    .font(.system(size: 16))
                    .frame(width: 20)
            }
            .buttonStyle(.appToolbar)
            .controlSize(.regular)
            .disabled(!homeEnabled)
            .accessibilityLabel("项目首页")
            .accessibilityAddTraits(selectedWorkspace == nil ? .isSelected : [])
            .help("返回项目首页")
        }

        if selectedWorkspace != nil {
            ToolbarItem(placement: .principal) { workspacePicker }
        } else {
            // Without a principal item, keep Settings on the trailing edge.
            ToolbarItem { Spacer() }
        }

        ToolbarItem(placement: .primaryAction) {
            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 16))
                    .frame(width: 20)
            }
            .buttonStyle(.appToolbar)
            .controlSize(.regular)
            .accessibilityLabel("软件设置")
            .help("软件设置")
        }
    }
}

extension View {
    func projectNavigation(_ navigation: ProjectWindowNavigation) -> some View {
        self
            .overlay(alignment: .top) {
                Rectangle().fill(AppPalette.border).frame(height: 1).allowsHitTesting(false)
            }
            .toolbar { navigation }
            .toolbar(.visible, for: .windowToolbar)
            .toolbarBackground(AppPalette.background, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .keepNavigationInFullScreen()
    }

    @ViewBuilder private func keepNavigationInFullScreen() -> some View {
        if #available(macOS 15.0, *) {
            windowToolbarFullScreenVisibility(.visible)
        } else {
            self
        }
    }
}
