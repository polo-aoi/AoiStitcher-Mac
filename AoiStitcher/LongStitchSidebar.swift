import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LongStitchSidebar: View {
    @ObservedObject var preferences: LongStitchPreferences
    var onWillChange: (() -> Void)? = nil
    @Binding var selectedWatermarkEdge: LongStitchEdge?
    var canvasLayout: LongStitchLayout? = nil
    var onLocateWatermark: ((LongStitchEdge) -> Void)? = nil
    var watermarkEditorRequestID: UUID? = nil
    @State private var path: [Route] = []
    @State private var lastWatermarkEdge = LongStitchEdge.bottom

    init(preferences: LongStitchPreferences,
         onWillChange: (() -> Void)? = nil,
         selectedWatermarkEdge: Binding<LongStitchEdge?> = .constant(nil),
         canvasLayout: LongStitchLayout? = nil,
         onLocateWatermark: ((LongStitchEdge) -> Void)? = nil,
         watermarkEditorRequestID: UUID? = nil) {
        self.preferences = preferences
        self.onWillChange = onWillChange
        self._selectedWatermarkEdge = selectedWatermarkEdge
        self.canvasLayout = canvasLayout
        self.onLocateWatermark = onLocateWatermark
        self.watermarkEditorRequestID = watermarkEditorRequestID
    }

    private enum Route: Hashable {
        case edgeEditor(LongStitchEdge)
        case library(LongStitchEdge?)
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LongStitchLayoutControls(preferences: preferences, lastWatermarkEdge: $lastWatermarkEdge,
                                             onWillChange: onWillChange) {
                        showEdgeEditor($0)
                    } openLibrary: { navigate(.library($0)) }
                    if let error = preferences.libraryError {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Label("水印库提示", systemImage: "exclamationmark.triangle")
                                .font(.callout.weight(.semibold))
                            Text(error).font(.caption).foregroundStyle(.secondary)
                            Button("重试") { preferences.retryLibraryMigration() }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { LongStitchStableScrollViewConfigurator() }
            }
            .opacity(path.isEmpty ? 1 : 0)
            .allowsHitTesting(path.isEmpty)
            .disabled(!path.isEmpty)
            .accessibilityHidden(!path.isEmpty)
            if let route = path.last {
                switch route {
                case .edgeEditor(let edge):
                    LongStitchEdgeEditor(preferences: preferences, edge: edge,
                                         canvasLayout: canvasLayout,
                                         onWillChange: onWillChange,
                                         onBack: goBack,
                                         onSelectEdge: showEdgeEditor,
                                         onLocateWatermark: onLocateWatermark,
                                         openLibrary: { target in
                                             endEditing()
                                             path = [.edgeEditor(target), .library(target)]
                                         })
                case .library(let target):
                    LongStitchWatermarkLibraryPage(
                        preferences: preferences, target: target, onBack: goBack,
                        onSelected: { itemID in
                            guard let target else { return }
                            onWillChange?()
                            preferences.selectWatermark(itemID, for: target)
                            goBack()
                        }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.background)
        .transaction { $0.animation = nil }
        .onChange(of: selectedWatermarkEdge) { _, edge in
            if let edge { showEdgeEditor(edge) }
        }
        .onChange(of: watermarkEditorRequestID) { _, _ in
            if let edge = selectedWatermarkEdge { showEdgeEditor(edge) }
        }
    }

    private func endEditing() { NSApp.keyWindow?.makeFirstResponder(nil) }
    private func navigate(_ route: Route) { endEditing(); path.append(route) }
    private func goBack() { endEditing(); if !path.isEmpty { path.removeLast() } }
    private func showEdgeEditor(_ edge: LongStitchEdge) {
        endEditing()
        selectedWatermarkEdge = edge
        lastWatermarkEdge = edge
        path = [.edgeEditor(edge)]
    }
}

struct LongStitchLayoutControls: View {
    @ObservedObject var preferences: LongStitchPreferences
    @Binding var lastWatermarkEdge: LongStitchEdge
    var onWillChange: (() -> Void)?
    var editEdge: (LongStitchEdge) -> Void
    var openLibrary: (LongStitchEdge?) -> Void

    // Keep the individual controls open even when a change happens to match a shortcut.
    @State private var editingIndividually = false

    private var mode: LongStitchMarginMode {
        editingIndividually ? .custom : preferences.settings.marginMode
    }

    private func update(_ mutation: (inout LongStitchSettings) -> Void) {
        var next = preferences.settings
        mutation(&next)
        guard next != preferences.settings else { return }
        onWillChange?()
        preferences.settings = next
    }

    private func selectMode(_ new: LongStitchMarginMode) {
        // Commit the previous editor before changing the set of edges it controls.
        LongStitchNumericEditing.commitDrafts()
        editingIndividually = new == .custom
        update { $0.applyMarginMode(new) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("排版").font(.callout.weight(.semibold))
                Spacer()
                Button("恢复默认") {
                    LongStitchNumericEditing.discardDrafts()
                    onWillChange?()
                    editingIndividually = false
                    lastWatermarkEdge = .bottom
                    preferences.restoreLayoutDefaults()
                }
                .buttonStyle(.borderless)
                .help("恢复方向、间距和留白设置，保留当前照片、导出设置和水印素材库。")
            }
            AppSegmentedPicker("排列方向", selection: Binding(
                get: { preferences.settings.direction },
                set: { value in update { $0.direction = value } }
            ), options: LongStitchDirection.allCases.map { AppSegment($0.title, value: $0) })
            .accessibilityLabel("长图排列方向")

            pixelControl("图片间距", value: Binding(
                get: { preferences.settings.spacing },
                set: { value in update { $0.spacing = value } }
            ), maximum: 300)
            Divider()
            Text("留白").font(.callout.weight(.semibold))
            AppSegmentedPicker("留白方式", selection: Binding(get: { mode }, set: selectMode),
                               options: LongStitchMarginMode.allCases.map { AppSegment($0.rawValue, value: $0) })
                .controlSize(.small)
            switch mode {
            case .off:
                EmptyView()
            case .bottom:
                pixelControl("底部留白", value: edgeBinding(.bottom, \.size), maximum: 600)
            case .uniform:
                pixelControl("四边留白", value: Binding(
                    get: { preferences.settings.bottom.size },
                    set: { value in update { $0.setUniformMarginSize(value) } }
                ), maximum: 600)
            case .custom:
                VStack(spacing: 7) {
                    ForEach(LongStitchEdge.allCases) { edge in
                        HStack(spacing: 7) {
                            Text(edge.title).fixedSize()
                            Toggle("\(edge.title)留白", isOn: edgeBinding(edge, \.isEnabled))
                                .toggleStyle(.appSwitch).controlSize(.small).fixedSize()
                            Group {
                                LongStitchIntegerSlider(value: edgeBinding(edge, \.size),
                                                        range: 0...600, label: "\(edge.title)留白")
                                    .controlSize(.small)
                                LongStitchNumberField(title: "\(edge.title)留白大小", value: edgeBinding(edge, \.size),
                                                      range: 0...16_384)
                                Text("px").foregroundStyle(.secondary)
                            }
                            .disabled(!preferences.settings[edge].isEnabled)
                        }
                    }
                }
            }
            Divider()
            LongStitchQuickWatermarks(preferences: preferences, onWillChange: onWillChange,
                                      editEdge: editEdge, openLibrary: openLibrary, target: $lastWatermarkEdge)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { editingIndividually = preferences.settings.marginMode == .custom }
        .onChange(of: preferences.settings.marginMode) { _, current in
            if current == .custom { editingIndividually = true }
        }
    }

    private func edgeBinding<Value>(_ edge: LongStitchEdge,
                                    _ key: WritableKeyPath<LongStitchMargin, Value>) -> Binding<Value> {
        Binding(get: { preferences.settings[edge][keyPath: key] },
                set: { value in update { $0[edge][keyPath: key] = value } })
    }

    private func pixelControl(_ title: String, value: Binding<Double>, maximum: Double) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                LongStitchNumberField(title: title, value: value, range: 0...16_384)
                Text("px").foregroundStyle(.secondary)
            }
            LongStitchIntegerSlider(value: value, range: 0...maximum, label: title)
        }
    }
}

private struct LongStitchQuickWatermarks: View {
    @ObservedObject var preferences: LongStitchPreferences
    var onWillChange: (() -> Void)?
    var editEdge: (LongStitchEdge) -> Void
    var openLibrary: (LongStitchEdge?) -> Void
    @Binding var target: LongStitchEdge
    @State private var importError: String?

    private var edges: [LongStitchEdge] { preferences.settings.watermarkEdges }
    private var edge: LongStitchEdge? { edges.contains(target) ? target : edges.first }
    private var library: WatermarkLibraryStore { preferences.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("留白水印").font(.callout.weight(.semibold))
                Spacer()
                Button { openLibrary(edge) } label: {
                    HStack(spacing: 4) {
                        Text("水印素材库")
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }.foregroundStyle(AppPalette.accent)
                }.buttonStyle(.borderless)
            }
            if let edge {
                if edges.count > 1 {
                    AppSegmentedPicker("水印位置", selection: Binding(get: { edge }, set: { target = $0 }),
                        options: edges.map {
                            AppSegment($0.title + (preferences.settings[$0].usesWatermark ? " •" : ""), value: $0)
                        }).controlSize(.small)
                }
                let current = library.item(id: preferences.settings[edge].watermarkID)
                if let current {
                    HStack(spacing: 8) {
                        LongStitchLibraryThumbnail(library: library, itemID: current.id)
                            .frame(width: 48, height: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(edge.title)水印").font(.caption).foregroundStyle(.secondary)
                            Text(current.name).lineLimit(1).truncationMode(.middle).help(current.name)
                        }
                        Spacer(minLength: 0)
                        Button("调整") { editEdge(edge) }.buttonStyle(.borderless).foregroundStyle(AppPalette.accent)
                        Button("移除") {
                            onWillChange?()
                            preferences.selectWatermark(nil, for: edge)
                        }.buttonStyle(.borderless).foregroundStyle(AppPalette.secondaryText).help("只移除\(edge.title)水印，保留库中的素材")
                    }
                }
                if !library.items.isEmpty {
                    if current == nil {
                        Text("点选图片添加\(edge.title)水印").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 7) {
                        ForEach(library.items.suffix(3).reversed()) { item in
                            Button {
                                guard library.image(for: item.id) != nil else {
                                    importError = "无法读取“\(item.name)”，请重新导入。"; return
                                }
                                onWillChange?()
                                preferences.selectWatermark(item.id, for: edge)
                            } label: {
                                LongStitchLibraryThumbnail(library: library, itemID: item.id)
                                    .frame(maxWidth: .infinity).frame(height: 46)
                                    .overlay { if current?.id == item.id {
                                        RoundedRectangle(cornerRadius: 5).strokeBorder(AppPalette.accent, lineWidth: 2)
                                    } }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).help("用于\(edge.title) • \(item.name)")
                            .accessibilityLabel("将\(item.name)用于\(edge.title)")
                            .accessibilityAddTraits(current?.id == item.id ? .isSelected : [])
                        }
                        Button { importOne(for: edge) } label: {
                            Image(systemName: "plus").frame(width: 26, height: 44)
                        }.buttonStyle(.appSecondary).help("导入并使用\(edge.title)水印")
                            .accessibilityLabel("导入并使用\(edge.title)水印")
                    }
                } else {
                    Button { importOne(for: edge) } label: {
                        Label("导入\(edge.title)水印…", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.appSecondary)
                }
            } else {
                Text("设置大于 0 的留白后，就能在这里添加水印。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: edges) { _, available in
            if !available.contains(target), let next = available.first { target = next }
        }
        .alert("无法使用水印", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("确定") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    private func importOne(for edge: LongStitchEdge) {
        guard let url = WatermarkFilePicker.choose(multiple: false).first else { return }
        do {
            let item = try library.importImage(from: url, name: "", note: "")
            onWillChange?()
            preferences.selectWatermark(item.id, for: edge)
        } catch { importError = error.localizedDescription }
    }
}

private struct LongStitchIntegerSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String

    var body: some View {
        AppSlider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) },
                              set: { value = $0.rounded() }), in: range) { editing in
            if editing { LongStitchNumericEditing.discardDrafts() }
        }
            .accessibilityLabel(label)
    }
}

struct LongStitchNumberField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var decimals = 0
    var onCommit: (() -> Void)? = nil
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .textFieldStyle(.appRoundedBorder).frame(width: 64)
            .focused($isFocused)
            .onSubmit { commit() }
            .onAppear { draft = formatted(value) }
            .onChange(of: value) { _, newValue in draft = formatted(newValue) }
            .onReceive(NotificationCenter.default.publisher(for: LongStitchNumericEditing.commitNotification)) { _ in
                if isFocused { commit() }
            }
            .onReceive(NotificationCenter.default.publisher(for: LongStitchNumericEditing.discardNotification)) { _ in
                draft = formatted(value)
            }
            .onChange(of: isFocused) { _, focused in if !focused { commit() } }
            .onDisappear { if isFocused { commit() } }
            .accessibilityLabel(title)
    }

    private func formatted(_ value: Double) -> String {
        decimals == 0 ? String(Int(value.rounded())) : String(format: "%.*f", decimals, value)
    }

    private func commit() {
        guard draft != formatted(value) else { return }
        guard let parsed = Double(draft.trimmingCharacters(in: .whitespacesAndNewlines)), parsed.isFinite else {
            draft = formatted(value); return
        }
        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
        if abs(value - clamped) > 0.000_001 {
            onCommit?()
            value = decimals == 0 ? clamped.rounded() : clamped
        }
        draft = formatted(value)
    }
}

enum LongStitchNumericEditing {
    static let commitNotification = Notification.Name("aoipic.longStitch.commitNumericDrafts")

    static func commitDrafts() {
        NotificationCenter.default.post(name: commitNotification, object: nil)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    static let discardNotification = Notification.Name("aoipic.longStitch.discardNumericDrafts")

    static func discardDrafts() {
        NotificationCenter.default.post(name: discardNotification, object: nil)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

struct LongStitchStableScrollViewConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let scrollView = view.enclosingScrollView else { return }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            if !scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = true }
            if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
        }
    }
}
