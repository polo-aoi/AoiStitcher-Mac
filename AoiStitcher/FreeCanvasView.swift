import SwiftUI
import AppKit
import UniformTypeIdentifiers

private struct CanvasCropSession: Identifiable {
    var id: UUID
    var item: StitchItem
}

private struct FreeCanvasExportControls: View {
    let isExporting: Bool
    let disabled: Bool
    let exportDisabled: Bool
    let isActive: Bool
    let logicalSize: CGSize
    let clear: () -> Void
    let export: () -> Void

    var body: some View {
        EditorActionBar(isExporting: isExporting, disabled: disabled, exportDisabled: exportDisabled,
                        clear: clear, export: export,
                        settingsControl: EditorSettingsPanelButton(
                            isEnabled: isActive && !isExporting,
                            contentRevision: "\(logicalSize.width):\(logicalSize.height)",
                            panelSize: CGSize(width: 340, height: 310),
                            content: { dismiss in
                                ExportSettingsView(workspace: .freeCanvas, logicalSize: logicalSize, onDone: dismiss)
                            }))
    }
}

struct FreeCanvasView: View {
    @ObservedObject var store: CanvasStore
    var isActive: Bool
    @EnvironmentObject private var projectLibrary: ProjectLibraryStore
    @EnvironmentObject private var projectBridge: ProjectEditorBridge
    @AppStorage("colorSchemeStyle") private var theme = AppPreferences.defaultTheme
    @AppStorage(AppPreferences.lastExportFolderKey) private var lastExportDir = ""
    @AppStorage(AppPreferences.canvasWheelBehaviorKey) private var wheelBehavior: CanvasScrollBehavior = .zoom
    @AppStorage(AppPreferences.canvasGestureBehaviorKey) private var gestureBehavior: CanvasScrollBehavior = .pan
    @AppStorage(AppPreferences.canvasZoomSensitivityKey) private var zoomSensitivity = 1.0
    @AppStorage(AppPreferences.canvasReverseZoomKey) private var reverseZoom = false
    @AppStorage(AppPreferences.canvasPanModeKey) private var panMode: DragPanMode = .rightMouse
    @AppStorage(AppPreferences.canvasPanKeyKey) private var panKey: LongStitchPanKey = .space
    @AppStorage(AppPreferences.canvasPaperPlacementKey) private var paperPlacement: CanvasPaperPlacement = .contain
    @State private var layoutMargin: CGFloat = 40
    @State private var layoutGap: CGFloat = 24
    @State private var isAdjustingGap = false
    @State private var hasStartedGapChange = false
    @State private var exportedFile: String?
    @State private var showingMissingBackgroundAlert = false
    @State private var cropSession: CanvasCropSession?
    @ObservedObject var paperLibrary: PaperLibraryStore = .shared
    var paperDefaults: UserDefaults = .standard
    @State private var recentPaperIDs: [UUID] = []

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                workspaceToolbar
                Divider()
                ZStack {
                    CanvasWorkspace(store: store, isActive: isActive, settings: interactionSettings,
                                    materialLibrary: projectLibrary,
                                    defaultPaperPlacement: paperPlacement,
                                    onCrop: startCrop, onReplace: chooseReplacement,
                                    onPaperDrop: { payload in
                                        guard payload.directory.standardizedFileURL == paperLibrary.directory,
                                              case .item(let id) = payload.node,
                                              let item = paperLibrary.items.first(where: { $0.id == id }) else { return false }
                                        usePaper(item, addingLayer: true)
                                        return true
                                    })
                    if !store.document.showsCanvas {
                        EditorEmptyState()
                    }
                    if store.isLoading {
                        VStack {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在读取照片…") }
                                .padding(12).background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                            Spacer()
                        }.padding(16).allowsHitTesting(false)
                    }
                }.clipped()
                if store.document.showsCanvas {
                    Text(interactionSettings.hint)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(AppPalette.background)
                }
            }
            Divider()
            sidebar
                .frame(width: EditorStyle.sidebarWidth)
                .background(AppPalette.background)
        }
        .preferredColorScheme(AppPalette.preferredScheme(theme))
        .onReceive(projectBridge.$request) { request in
            guard request?.operation == .freeCanvas else { return }
            DispatchQueue.main.async { receiveProjectImages() }
        }
        .onAppear {
            projectBridge.observeCanvas(store)
            recentPaperIDs = PaperRecentHistory.ids(for: .freeCanvas, root: paperLibrary.directory, defaults: paperDefaults)
        }
        .onChange(of: paperLibrary.directory) { _, root in
            recentPaperIDs = PaperRecentHistory.ids(for: .freeCanvas, root: root, defaults: paperDefaults)
        }
        .onChange(of: paperLibrary.items) { previous, current in
            let oldByID = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
            for item in current where item.color == nil {
                guard store.document.layers.contains(where: { $0.paperLibraryID == item.id }),
                      let old = oldByID[item.id], old.contentRevision != item.contentRevision else { continue }
                let url = paperLibrary.url(for: item)
                Task {
                    let loaded = await Task.detached(priority: .userInitiated) {
                        CanvasImageLoader.load(url)
                    }.value
                    guard let loaded, paperLibrary.items.contains(where: {
                        $0.id == item.id && $0.contentRevision == item.contentRevision
                    }) else { return }
                    store.refreshPaperLibraryImage(id: item.id, name: item.displayName,
                                                   image: loaded.image, preview: loaded.preview)
                }
            }
        }
        .onChange(of: store.isLoading) { _, loading in
            if !loading { receiveProjectImages() }
        }
        .onChange(of: store.isExporting) { _, exporting in
            if !exporting { receiveProjectImages() }
        }
        .onChange(of: store.document.arrangement, initial: true) { _, arrangement in
            if let arrangement {
                layoutMargin = arrangement.margin
                layoutGap = arrangement.gap
            } else {
                finishGapAdjustment()
            }
        }
        .onChange(of: isActive) { _, active in
            if !active { finishGapAdjustment() }
        }
        .onDisappear { finishGapAdjustment() }
        .sheet(item: $cropSession) { session in
            CropEditorView(item: session.item) { updated in
                store.updateCrop(updated, layerID: session.id); cropSession = nil
            } onCancel: { cropSession = nil }
        }
        .alert("AoiStitcher", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("确定") { store.message = nil }
        } message: { Text(store.message ?? "") }
        .alert("导出成功", isPresented: Binding(get: { exportedFile != nil }, set: { if !$0 { exportedFile = nil } })) {
            Button("保留画布", role: .cancel) { exportedFile = nil }
            if !projectBridge.status(for: .freeCanvas).hasUnexportedChanges {
                Button("清空画布", role: .destructive) { clearCanvas(); exportedFile = nil }
            }
        } message: { Text("图片已保存：\(exportedFile ?? "")") }
        .alert("当前没有背景", isPresented: $showingMissingBackgroundAlert) {
            Button("返回添加背景", role: .cancel) {}
            Button("继续导出", role: .destructive) { performExport() }
        } message: {
            Text("当前画布只有照片，没有纯色背景或纸张。仍要导出吗？")
        }
    }

    private var interactionSettings: CanvasInteractionSettings {
        CanvasInteractionSettings(wheelBehavior: wheelBehavior, gestureBehavior: gestureBehavior,
                                  zoomSensitivity: zoomSensitivity, reverseZoom: reverseZoom,
                                  panMode: panMode, panKey: panKey)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            EditorSidebarHeader {
                Button { store.importImages() } label: {
                    Label("添加照片", systemImage: "photo.badge.plus").frame(maxWidth: .infinity)
                }.buttonStyle(.appPrimary).disabled(store.isLoading || store.isExporting)
            }
            EditorInspector {
                canvasControls
                Divider()
                layoutControls
                Divider()
                layersControls
            } papers: { visible in
                VStack(spacing: 0) {
                    EditorPaperOptions(selection: paperSelection, identifierPrefix: "canvas") { color, source in
                        guard visible, isActive, !store.isLoading, !store.isExporting, cropSession == nil else { return }
                        finishGapAdjustment()
                        if let color {
                            store.setBackground(CanvasColor(color), fromColorPicker: source == .colorPicker)
                        } else {
                            store.clearBackground()
                        }
                    }
                    .disabled(!isActive || store.isLoading || store.isExporting || cropSession != nil)
                    Divider()
                    PaperLibrarySidebar(library: paperLibrary, context: .freeCanvas,
                                        isActive: isActive, isVisible: visible,
                                        isApplying: store.isLoading || store.isExporting,
                                        recentIDs: recentPaperIDs, appliedID: currentPaper?.paperLibraryID,
                                        onUse: { usePaper($0) }, onAddLayer: { usePaper($0, addingLayer: true) },
                                        onImageReplaced: { item, image, preview in
                                            store.refreshPaperLibraryImage(id: item.id, name: item.displayName,
                                                                           image: image, preview: preview)
                                        }, preferences: paperDefaults)
                }
            }
            Divider()
            exportControls
        }
    }

    private var currentPaper: CanvasLayer? {
        if let layer = store.selectedLayer, layer.kind == .paper { return layer }
        return store.document.layers.first { $0.kind == .paper }
    }

    private var paperSelection: EditorPaperOptions.Selection {
        if let paper = currentPaper { return .library(paper.name) }
        guard store.document.hasChosenBase else { return .unset }
        let base = store.document.background
        return base.alpha == 0 ? .none : .solid(base.nsColor)
    }

    private var workspaceToolbar: some View {
        EditorToolbar {
            Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(store.undoCount == 0).help("撤销（⌘Z）").accessibilityLabel("撤销")
            Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(store.redoCount == 0).help("重做（⇧⌘Z）").accessibilityLabel("重做")
            Divider().frame(height: 18)
            ViewThatFits(in: .horizontal) {
                Text("\(store.photoCount) 张照片 · \(store.paperCount) 张纸张")
                Text("\(store.photoCount) 张照片")
            }
            .font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { store.fitRequest += 1 } label: { Label("适合窗口", systemImage: "viewfinder") }
                .fixedSize().help("将画布放回窗口中心")
            Text("\(Int(store.displayedZoom * 100))%").font(.callout.monospacedDigit()).frame(width: 48)
        }
    }

    private var canvasControls: some View {
        EditorSection("画布") {
            HStack(spacing: 8) {
                Picker("画布比例", selection: canvasRatioBinding) {
                    if CanvasAspectRatio.matching(store.document.size) == .custom {
                        Text(String(format: "原作品比例 %.2f:1", store.document.aspectRatio))
                            .tag(CanvasAspectRatio.custom).disabled(true)
                    }
                    ForEach(CanvasAspectRatio.allCases.filter { $0 != .custom }) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                Button { store.swapCanvasOrientation() } label: {
                    Label("横竖切换", systemImage: "arrow.left.arrow.right").labelStyle(.iconOnly)
                }
                .disabled(store.document.size.width == store.document.size.height)
                .help("横竖切换：互换画布宽高，例如 3:2 与 2:3")
                .accessibilityLabel("互换画布宽高")
            }
        }
    }

    private var layoutControls: some View {
        EditorSection("快捷排版") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    arrangementButton("左右排", icon: "rectangle.split.2x1", horizontal: true)
                    arrangementButton("上下排", icon: "rectangle.split.1x2", horizontal: false)
                }
                .disabled(!canArrange || store.isLoading || store.isExporting)
                HStack {
                    CanvasNumberField(title: "留白", value: arrangementMarginBinding)
                    CanvasNumberField(title: "间距", value: arrangementGapBinding)
                }
                .disabled(store.isLoading || store.isExporting)
                AppSlider(value: arrangementGapBinding, in: 0...max(1, store.maximumArrangementGap)) { editing in
                    isAdjustingGap = editing
                    if !editing { finishGapAdjustment() }
                }
                .disabled(store.document.arrangement == nil || arrangedPhotoCount < 2
                          || store.isLoading || store.isExporting)
                .accessibilityLabel("照片间距")
                Text(store.document.arrangement == nil
                     ? "选择排版方向后，可实时调整照片间距。"
                     : "横排等高，竖排等宽；照片整体适应画布。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var layersControls: some View {
        EditorSection("画布图层") {
            VStack(alignment: .leading, spacing: 4) {
                if store.document.layers.isEmpty {
                    Text("照片和纸张会显示在这里。").font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
                }
                if !store.document.layers.isEmpty {
                    CanvasLayersList(store: store, onCrop: startCrop, onReplace: chooseReplacement)
                        .frame(height: min(264, CGFloat(store.document.layers.count) * 44 + 4))
                }
                if let layer = store.selectedLayer, layer.kind == .paper, layer.image == nil {
                    ColorPicker("纸张颜色", selection: paperColorBinding, supportsOpacity: false)
                        .disabled(layer.locked || store.isLoading || store.isExporting)
                }
            }
        }
    }

    private var exportControls: some View {
        FreeCanvasExportControls(isExporting: store.isExporting,
                                 disabled: !store.document.showsCanvas || store.isLoading,
                                 exportDisabled: !store.document.hasContent,
                                 isActive: isActive, logicalSize: store.document.size,
                                 clear: clearCanvas, export: exportCanvas)
    }

    private var arrangedPhotoCount: Int {
        store.document.layers.filter { $0.kind == .photo && !$0.locked }.count
    }

    private var canArrange: Bool { arrangedPhotoCount > 0 }

    private func arrangementButton(_ title: String, icon: String, horizontal: Bool) -> some View {
        let selected = store.document.arrangement?.direction == (horizontal ? .horizontal : .vertical)
        return Button { arrange(horizontal: horizontal) } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(.appSecondary)
        .tint(selected ? AppPalette.accent : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var arrangementMarginBinding: Binding<CGFloat> {
        Binding(get: { store.document.arrangement?.margin ?? layoutMargin }, set: { value in
            guard value.isFinite else { return }
            layoutMargin = max(0, value)
            store.updateArrangement(margin: layoutMargin)
        })
    }

    private var arrangementGapBinding: Binding<CGFloat> {
        Binding(get: { store.document.arrangement?.gap ?? layoutGap }, set: { value in
            guard value.isFinite else { return }
            let gap = max(0, value)
            guard gap != (store.document.arrangement?.gap ?? layoutGap) else { return }
            if isAdjustingGap, !hasStartedGapChange, store.document.arrangement != nil {
                store.beginContinuousChange()
                hasStartedGapChange = true
            }
            layoutGap = gap
            store.updateArrangement(gap: gap)
        })
    }

    private func finishGapAdjustment() {
        if hasStartedGapChange { store.endContinuousChange() }
        hasStartedGapChange = false
        isAdjustingGap = false
    }

    private func usePaper(_ item: PaperLibraryItem, addingLayer: Bool = false) {
        finishGapAdjustment()
        let root = paperLibrary.directory
        func recordUse() {
            recentPaperIDs = PaperRecentHistory.record(item.id, for: .freeCanvas, root: root, defaults: paperDefaults)
        }
        if let color = item.color {
            if store.usePaperColor(CanvasColor(color.nsColor), name: item.displayName,
                                   libraryID: item.id, addingLayer: addingLayer) { recordUse() }
        } else {
            store.usePaperImage(at: paperLibrary.url(for: item), name: item.displayName,
                                libraryID: item.id, addingLayer: addingLayer,
                                placement: paperPlacement, onSuccess: recordUse)
        }
    }
    private var paperColorBinding: Binding<Color> {
        Binding(get: { Color(store.selectedLayer?.color.nsColor ?? .white) }, set: { color in
            guard let id = store.selectedLayer?.id else { return }
            store.editLayer(id) { $0.color = CanvasColor(NSColor(color)) }
        })
    }
    private var canvasRatioBinding: Binding<CanvasAspectRatio> {
        Binding(get: { CanvasAspectRatio.matching(store.document.size) }, set: { preset in
            guard let value = preset.value else { return }
            store.resizeCanvas(CGSize(width: store.document.size.width, height: store.document.size.width / value))
        })
    }
    private func arrange(horizontal: Bool) {
        finishGapAdjustment()
        store.arrange(horizontal: horizontal, margin: layoutMargin, gap: layoutGap)
    }
    private func startCrop(_ layer: CanvasLayer) {
        guard !layer.locked, !store.isLoading, !store.isExporting, let item = layer.photo else { return }
        store.selectedID = layer.id
        store.isLoading = true
        Task {
            defer { store.isLoading = false }
            do {
                let original = try await item.forEditing()
                guard store.document.layers.contains(where: { $0.id == layer.id && $0.photo?.id == original.id }) else { return }
                cropSession = CanvasCropSession(id: layer.id, item: original)
            } catch { store.message = error.localizedDescription }
        }
    }
    private func chooseReplacement(_ layer: CanvasLayer) {
        guard !layer.locked, !store.isLoading, !store.isExporting else { return }
        let panel = AppFilePanels.open(title: layer.kind == .paper ? "替换纸张" : "替换照片", prompt: "替换")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = layer.kind == .paper ? "选择替换此纸张的图片" : "选择替换此照片的图片"
        panel.directoryURL = layer.photo?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if layer.kind == .paper { store.replacePaperImage(with: url, layerID: layer.id) }
        else { store.replacePhoto(with: url, layerID: layer.id) }
    }
    private func exportCanvas() {
        if store.shouldWarnMissingBackground {
            showingMissingBackgroundAlert = true
            return
        }
        performExport()
    }

    private func performExport() {
        guard !store.isLoading, !store.isExporting else { return }
        let configuration = ExportDraft.load(.freeCanvas)
        guard let pixels = configuration.pixelValue else { return }
        let edge = configuration.edge
        do { _ = try ExportSizing.outputSize(for: store.document.size, pixels: pixels, edge: edge) }
        catch { store.message = error.localizedDescription; return }
        var render = CanvasRenderSnapshot(store.document)
        let paperIDs = Set(store.document.layers.compactMap(\.paperLibraryID))
        render.protectedInputs += paperLibrary.items.filter { paperIDs.contains($0.id) }.map { paperLibrary.url(for: $0) }
        let snapshot = render
        let signature = ProjectCompositionSignature.canvas(snapshot)
        let projectContext = projectLibrary.captureExport(operation: .freeCanvas, sourceURLs: snapshot.sourceURLs)
        let png = configuration.png
        let panel = AppFilePanels.save(title: "导出自由画布",
                                       fileName: png ? "AoiStitcher-自由画布.png" : "AoiStitcher-自由画布.jpg")
        panel.allowedContentTypes = [png ? .png : .jpeg]
        panel.directoryURL = AppPreferences.exportFolder()
        projectBridge.beginExport()
        guard panel.runModal() == .OK, let url = panel.url else { projectBridge.endExport(); return }
        store.isExporting = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try CanvasRenderer.export(snapshot, pixels: pixels, edge: edge, png: png, to: url) }
            DispatchQueue.main.async {
                store.isExporting = false
                projectBridge.endExport()
                switch result {
                case .success:
                    lastExportDir = url.deletingLastPathComponent().path
                    projectBridge.didExport(operation: .freeCanvas, signature: signature)
                    if let projectContext { projectLibrary.recordExport(projectContext, outputURL: url) }
                    exportedFile = url.lastPathComponent
                case .failure(let error): store.message = AppUserFacingError.message(for: error, action: "导出")
                }
            }
        }
    }

    private func receiveProjectImages() {
        guard !store.isLoading, !store.isExporting,
              let request = projectBridge.request, request.operation == .freeCanvas else { return }
        projectBridge.observeCanvas(store)
        store.importURLs(request.urls, projectMode: request.mode)
        projectBridge.consume(id: request.id)
    }

    private func clearCanvas() {
        store.clear()
        store.fitRequest += 1
    }
}

private struct CanvasNumberField: View {
    var title: String
    @Binding var value: CGFloat
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.callout)
            TextField(title, value: $value.asDouble, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.appRoundedBorder).frame(maxWidth: .infinity)
        }
    }
}
