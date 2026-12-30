import SwiftUI

struct DragPanSettingsFields: View {
    let title: String
    @Binding var mode: DragPanMode
    @Binding var key: LongStitchPanKey

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            AppSegmentedPicker(title, selection: $mode, options: [
                AppSegment("右键拖动", value: .rightMouse),
                AppSegment("按键 + 左键", value: .keyboard)
            ]).frame(width: 236)
        }
        if mode == .keyboard {
            HStack {
                Text("按住按键")
                Spacer()
                Picker("按住按键", selection: $key) {
                    ForEach(LongStitchPanKey.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width: 148)
            }
            Text("按住\(key.title)，再用左键拖动。").settingsNote()
        }
    }
}

struct InteractionSettingsView: View {
    let workspace: AppWorkspace
    @ObservedObject var preferences: LongStitchPreferences
    let defaults: UserDefaults
    @AppStorage(AppPreferences.gridPanModeKey) private var gridMode: DragPanMode = .rightMouse
    @AppStorage(AppPreferences.gridPanKeyKey) private var gridKey: LongStitchPanKey = .space
    @State private var showingSetup = false
    @State private var showingShortcuts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button { showingShortcuts = true } label: {
                    Label("快捷键说明", systemImage: "keyboard")
                }
                .buttonStyle(SettingsLink())
                .accessibilityIdentifier("shortcut-reference-open")
                Spacer()
                Button("试用与设置…") { showingSetup = true }
                    .buttonStyle(SettingsLink())
                    .accessibilityIdentifier("guide-tool-open")
            }
            .sheet(isPresented: $showingSetup) {
                GuideSetupView(workspace: workspace, defaults: defaults, preferences: preferences)
            }
            .sheet(isPresented: $showingShortcuts) {
                ShortcutReferenceView(workspace: workspace, preferences: preferences, defaults: defaults)
            }
            switch workspace {
            case .gridCollage:
                SettingsCard {
                    Text("调整取景").font(.headline)
                    DragPanSettingsFields(title: "框内移动图片", mode: $gridMode, key: $gridKey)
                }
                SettingsCard {
                    Text("常用操作").font(.headline)
                    shortcut("选中图片", action: "单击")
                    Divider()
                    shortcut("交换图片", action: "左键拖到另一格")
                    Divider()
                    shortcut("缩放选中的图片", action: "鼠标滚轮或触控板捏合")
                }
            case .freeCanvas:
                CanvasInteractionSettingsView(defaults: defaults)
            case .longStitch:
                SettingsCard {
                    CanvasNavigationFields(workspace: .longStitch, mode: $preferences.settings.panMode, key: $preferences.settings.panKey,
                                           wheel: $preferences.settings.wheelBehavior,
                                           gesture: $preferences.settings.gestureBehavior,
                                           sensitivity: $preferences.settings.zoomSensitivity,
                                           reverse: $preferences.settings.reverseZoom)
                }
            }
            Button("恢复\(workspace.title)操作默认值") {
                switch workspace {
                case .gridCollage: AppPreferences.restoreGridCollageInteractionDefaults(in: defaults)
                case .freeCanvas: AppPreferences.restoreCanvasInteractionDefaults(in: defaults)
                case .longStitch:
                    LongStitchNumericEditing.discardDrafts()
                    preferences.restoreInteractionDefaults()
                }
            }
        }
    }

    private func shortcut(_ title: String, action: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(action).foregroundStyle(.secondary)
        }
    }
}

private struct CanvasInteractionSettingsView: View {
    let defaults: UserDefaults
    @AppStorage(AppPreferences.canvasWheelBehaviorKey) private var wheel: CanvasScrollBehavior = .zoom
    @AppStorage(AppPreferences.canvasGestureBehaviorKey) private var gesture: CanvasScrollBehavior = .pan
    @AppStorage(AppPreferences.canvasZoomSensitivityKey) private var sensitivity = 1.0
    @AppStorage(AppPreferences.canvasReverseZoomKey) private var reverse = false
    @AppStorage(AppPreferences.canvasPanModeKey) private var mode: DragPanMode = .rightMouse
    @AppStorage(AppPreferences.canvasPanKeyKey) private var key: LongStitchPanKey = .space
    @AppStorage(AppPreferences.canvasPaperPlacementKey) private var placement: CanvasPaperPlacement = .contain

    var body: some View {
        SettingsCard {
            CanvasNavigationFields(workspace: .freeCanvas, mode: $mode, key: $key, wheel: $wheel, gesture: $gesture,
                                   sensitivity: $sensitivity, reverse: $reverse)
        }
        SettingsCard {
            HStack {
                Text("新纸张适配").font(.headline)
                Spacer()
                Button("恢复纸张默认值") { AppPreferences.restoreFreeCanvasPaperDefaults(in: defaults) }
                    .buttonStyle(SettingsLink()).disabled(placement == .contain)
            }
            AppSegmentedPicker("新纸张适配", selection: $placement,
                               options: CanvasPaperPlacement.allCases.map { AppSegment($0.title, value: $0) })
            Text("完整适配显示整张纸张，铺满画布可能裁切边缘。").settingsNote()
        }
    }
}

/// Both editors present the same navigation controls, each backed by its own preferences.
private struct CanvasNavigationFields: View {
    let workspace: AppWorkspace
    @Binding var mode: DragPanMode
    @Binding var key: LongStitchPanKey
    @Binding var wheel: CanvasScrollBehavior
    @Binding var gesture: CanvasScrollBehavior
    @Binding var sensitivity: Double
    @Binding var reverse: Bool

    private func scrollRow(_ title: String, selection: Binding<CanvasScrollBehavior>) -> some View {
        HStack {
            Text(title)
            Spacer()
            AppSegmentedPicker(title, selection: selection,
                               options: CanvasScrollBehavior.allCases.map { AppSegment($0.title, value: $0) })
                .frame(width: 236)
        }
    }

    var body: some View {
        Group {
            DragPanSettingsFields(title: "拖动画布", mode: $mode, key: $key)
            Divider()
            scrollRow("鼠标滚轮", selection: $wheel)
            if workspace == .longStitch, wheel == .pan {
                Label("按住右键，再拨动滚轮可缩放。松开右键恢复平移。", systemImage: "computermouse")
                    .settingsNote()
            }
            scrollRow("触控板双指滚动", selection: $gesture)
            HStack {
                Text("缩放灵敏度")
                AppSlider(value: $sensitivity, in: 0.25...3, step: 0.05)
                    .accessibilityLabel("缩放灵敏度")
                Text(String(format: "%.2f×", sensitivity)).monospacedDigit().frame(width: 52)
            }
            .disabled(!canScrollZoom)
            SettingsToggle(title: CanvasScrollBehavior.reverseLabel(wheel: wheel, gesture: gesture, in: workspace), value: $reverse)
                .disabled(!canScrollZoom)
            if !canScrollZoom {
                Text("捏合可缩放。将滚轮或双指滚动设为缩放，即可调整灵敏度和方向。").settingsNote()
            } else {
                Text("触控板捏合始终缩放，缩放以指针为中心。").settingsNote()
            }
            Label("在画布上按 Q，让画面适合窗口并居中。", systemImage: "viewfinder")
                .font(.callout.weight(.medium))
        }
    }

    private var canScrollZoom: Bool {
        workspace == .longStitch || wheel == .zoom || gesture == .zoom
    }
}
