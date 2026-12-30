import SwiftUI
import AppKit
import UniformTypeIdentifiers

private struct GridCollageCropSession: Identifiable {
    let id = UUID()
    let slotID: String
    let item: StitchItem
}

/// macOS workspace for standard split-tree collages. The view owns only
/// interaction and presentation; image loading, layout state, and rendering
/// remain in the shared collage model and renderer.
struct GridCollageView: View {
    @ObservedObject var store: GridCollageStore
    var isActive: Bool
    @EnvironmentObject private var projectLibrary: ProjectLibraryStore
    @EnvironmentObject private var projectBridge: ProjectEditorBridge

    @AppStorage("colorSchemeStyle") private var theme = AppPreferences.defaultTheme
    private var isExporting: Bool { store.isExporting }
    @AppStorage(AppPreferences.lastExportFolderKey) private var lastExportDir = ""
    @State private var resultMessage: String?
    @State private var exportedURL: URL?
    @State private var alertMessage: String?
    @State private var cropSession: GridCollageCropSession?
    @State private var isPreparingCrop = false
    @AppStorage(AppPreferences.gridPanModeKey) private var panMode: DragPanMode = .rightMouse
    @AppStorage(AppPreferences.gridPanKeyKey) private var panKey: LongStitchPanKey = .space
    @ObservedObject var paperLibrary: PaperLibraryStore = .shared
    var paperDefaults: UserDefaults = .standard
    @State private var recentPaperIDs: [UUID] = []
    @State private var selectedPaperID: UUID?
    @State private var selectedPaperRevision: String?
    @State private var dragPreview: GridCollageDragPreview?
    @State private var pendingSlotRemoval: (targetCount: Int, photos: [GridCollagePhotoRemoval])?
    @State private var selectedToolbarSize = CGSize(width: 250, height: 36)
    @State private var acceptsFileDrops = false
    @State private var fileDropGeneration = UUID()

    private var canInteract: Bool {
        isActive && !isExporting && !store.isLoading && !isPreparingCrop && cropSession == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            workspace
            Divider()
            sidebar
                .frame(width: EditorStyle.sidebarWidth)
                .background(AppPalette.background)
        }
        .preferredColorScheme(AppPalette.preferredScheme(theme))
        .onReceive(projectBridge.$request) { request in
            guard request?.operation == .gridCollage else { return }
            DispatchQueue.main.async { receiveProjectImages() }
        }
        .onAppear {
            acceptsFileDrops = canInteract
            projectBridge.observeGrid(store)
            recentPaperIDs = PaperRecentHistory.ids(for: .gridCollage, root: paperLibrary.directory, defaults: paperDefaults)
        }
        .onChange(of: paperLibrary.directory) { _, root in
            recentPaperIDs = PaperRecentHistory.ids(for: .gridCollage, root: root, defaults: paperDefaults)
            reconcileSelectedPaper()
        }
        .onChange(of: paperLibrary.items) { _, _ in reconcileSelectedPaper() }
        .onDisappear {
            acceptsFileDrops = false
            fileDropGeneration = UUID()
        }
        .onChange(of: canInteract) { _, canImport in
            acceptsFileDrops = canImport
            fileDropGeneration = UUID()
        }
        .onChange(of: store.isLoading) { _, loading in
            if !loading {
                receiveProjectImages()
                reconcileSelectedPaper()
            }
        }
        .onChange(of: isExporting) { _, exporting in
            if !exporting { receiveProjectImages() }
        }
        .onChange(of: isActive) { _, active in
            if !active {
                dragPreview = nil
            }
        }
        .onChange(of: store.status) { _, _ in
            if !isExporting {
                resultMessage = nil
                exportedURL = nil
            }
        }
        .sheet(item: $cropSession) { session in
            CropEditorView(item: session.item) { updated in
                store.applyCrop(updated, for: session.slotID)
                cropSession = nil
            } onCancel: {
                cropSession = nil
            }
            .id(session.id)
        }
        .alert("标准拼图", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("确定") { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("减少拼图格数？", isPresented: Binding(
            get: { pendingSlotRemoval != nil },
            set: { if !$0 { pendingSlotRemoval = nil } }
        ), titleVisibility: .visible) {
            if let pendingSlotRemoval {
                Button("移除照片并减少到 \(pendingSlotRemoval.targetCount) 个格子", role: .destructive) {
                    confirmSlotCountChange(pendingSlotRemoval)
                }
            }
            Button("取消", role: .cancel) { pendingSlotRemoval = nil }
        } message: {
            if let pendingSlotRemoval {
                let names = pendingSlotRemoval.photos.map(\.name).joined(separator: "、")
                Text("将移除末尾格子中的 \(pendingSlotRemoval.photos.count) 张照片：\(names)。此操作不会修改原始图片文件。")
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            EditorSidebarHeader {
                Button { store.importPhotos() } label: {
                    Label(store.isLoading ? "正在添加…" : "添加照片", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!canInteract)
                .keyboardShortcut("o", modifiers: .command)
            }
            EditorInspector {
                templateSelector
                Divider()
                styleControls
            } papers: { visible in
                VStack(spacing: 0) {
                    EditorPaperOptions(selection: paperSelection, identifierPrefix: "grid") { color, _ in
                        guard visible, canInteract else { return }
                        selectedPaperID = nil
                        selectedPaperRevision = nil
                        store.setPlainPaper(color.map { CollageColor($0) })
                    }
                    Divider()
                    PaperLibrarySidebar(library: paperLibrary, context: .gridCollage,
                                        isActive: isActive, isVisible: visible,
                                        isApplying: !canInteract, recentIDs: recentPaperIDs,
                                        appliedID: store.state.style.paperKind == .library ? selectedPaperID : nil,
                                        onUse: usePaper, onAddLayer: nil,
                                        onImageReplaced: { item, _, _ in
                                            if selectedPaperID == item.id {
                                                selectedPaperRevision = nil
                                                reconcileSelectedPaper()
                                            }
                                        }, preferences: paperDefaults)
                }
            }
            .disabled(!canInteract)
            Divider()
            EditorActionBar(isExporting: isExporting,
                            disabled: !canInteract || store.photoCount == 0,
                            clearTitle: "清空拼图",
                            requiresClearConfirmation: projectBridge.status(for: .gridCollage).hasUnexportedChanges,
                            clear: {
                                guard canInteract else { return }
                                store.clearAll()
                                resultMessage = nil
                                exportedURL = nil
                            },
                            export: beginExport,
                            settingsControl: EditorSettingsPanelButton(
                                isEnabled: canInteract,
                                contentRevision: "\(store.state.logicalSize.width):\(store.state.logicalSize.height)",
                                panelSize: CGSize(width: 340, height: 310),
                                content: { dismiss in
                                    ExportSettingsView(workspace: .gridCollage, logicalSize: store.state.logicalSize,
                                                       onDone: dismiss)
                                }))
                .disabled(!canInteract)
        }
    }

    private var styleControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("画布样式").font(.callout.weight(.semibold))
                Spacer()
                Button("恢复默认样式") { store.resetStyleToDefaults() }
                    .buttonStyle(.borderless)
                    .disabled(!canInteract)
                    .accessibilityLabel("恢复画布样式默认值")
                    .help("恢复间距、留白和圆角，保留当前纸张。")
            }
            styleSlider("格子间距", value: styleBinding(\.gap), range: 0...48)
            styleSlider("画布留白", value: styleBinding(\.padding), range: 0...80)
            styleSlider("格子圆角", value: styleBinding(\.borderRadius), range: 0...48)
        }
    }

    private var paperSelection: EditorPaperOptions.Selection {
        switch store.state.style.paperKind {
        case .none: return .none
        case .solid: return .solid(store.state.style.backgroundColor.nsColor)
        case .library: return .library(currentPaperName ?? "已选纸张")
        }
    }

    private var currentPaperName: String? {
        guard store.state.style.paperKind == .library else { return nil }
        return paperLibrary.items.first { $0.id == selectedPaperID }?.displayName
            ?? store.state.style.backgroundImageURL?.deletingPathExtension().lastPathComponent
    }

    private func usePaper(_ item: PaperLibraryItem) {
        let root = paperLibrary.directory
        applyPaper(item) {
            selectedPaperID = item.id
            selectedPaperRevision = item.contentRevision
            recentPaperIDs = PaperRecentHistory.record(item.id, for: .gridCollage, root: root, defaults: paperDefaults)
        }
    }

    private func applyPaper(_ item: PaperLibraryItem, onSuccess: @escaping () -> Void) {
        guard let color = item.color else {
            store.setBackgroundImage(paperLibrary.url(for: item), onSuccess: onSuccess)
            return
        }
        // Older color files can contain transparent pixels. Use the saved color
        // for both display and export, without rewriting the user's library.
        guard let image = color.image else {
            alertMessage = "无法创建纯色纸张，请重试。"
            return
        }
        var style = store.state.style
        style.setPaper(color: .white, image: image)
        store.setStyle(style)
        onSuccess()
    }

    private func reconcileSelectedPaper() {
        guard store.state.style.paperKind == .library, let id = selectedPaperID, !store.isLoading,
              let item = paperLibrary.items.first(where: { $0.id == id }) else { return }
        let url = item.color == nil ? paperLibrary.url(for: item) : nil
        guard store.state.style.backgroundImageURL != url || selectedPaperRevision != item.contentRevision else { return }
        applyPaper(item) {
            selectedPaperRevision = item.contentRevision
        }
    }

    private func styleSlider(_ title: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue))")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            AppSlider(value: value, in: range, step: 1)
                .accessibilityLabel(title)
                .disabled(!canInteract)
        }
    }

    private func styleBinding(_ keyPath: WritableKeyPath<CollageStyle, CGFloat>) -> Binding<CGFloat> {
        Binding(
            get: { store.state.style[keyPath: keyPath] },
            set: { value in
                var style = store.state.style
                style[keyPath: keyPath] = value
                store.setStyle(style)
            }
        )
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            EditorToolbar {
                HStack(spacing: 5) {
                    Text("\(store.photoCount) 张照片 · \(store.slotCount) 个格子")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize()
                    Button { requestSlotCountChange(store.slotCount - 1) } label: {
                        Image(systemName: "minus")
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.appSecondary).controlSize(.mini)
                    .disabled(!canInteract || store.slotCount <= GridCollageTemplates.supportedCounts.lowerBound)
                    .help("减少一个拼图格")
                    .accessibilityLabel("减少一个拼图格")
                    Button { requestSlotCountChange(store.slotCount + 1) } label: {
                        Image(systemName: "plus")
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.appSecondary).controlSize(.mini)
                    .disabled(!canInteract || store.slotCount >= GridCollageTemplates.supportedCounts.upperBound)
                    .help("增加一个空白拼图格")
                    .accessibilityLabel("增加一个拼图格")
                }
                if store.isLoading { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
                if store.photoCount > 0 {
                    let pan = panMode.dragDescription(key: panKey)
                    ViewThatFits(in: .horizontal) {
                        Text("\(pan)调整取景 · 左键拖到另一格交换")
                        Text("\(pan)取景")
                        Image(systemName: "info.circle")
                    }
                    .font(.caption).foregroundStyle(AppPalette.secondaryText)
                    .help("\(pan)调整取景，左键拖到另一格交换照片，滚轮或捏合缩放。可在「设置 → 操作与快捷键 → 标准拼图」中更改拖动方式。")
                    Spacer(minLength: 0)
                }
                Menu {
                    ForEach(CollageAspectRatio.allCases) { ratio in
                        Button {
                            store.setAspectRatio(ratio)
                        } label: {
                            if store.state.aspectRatio == ratio {
                                Label(ratio.rawValue, systemImage: "checkmark")
                            } else {
                                Text(ratio.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(store.state.aspectRatio.rawValue, systemImage: "aspectratio")
                }
                .fixedSize().help("切换画布比例")
                .disabled(!canInteract)
            }
            Divider()
            canvas
            if store.photoCount > 0 && showsResultBar {
                Divider()
                resultBar
            }
        }
    }

    private var canvas: some View {
        ZStack {
            AppPalette.surface
            if store.photoCount == 0 {
                EditorEmptyState()
                    .overlay(alignment: .bottom) {
                        if showsResultBar {
                            VStack(spacing: 0) {
                                Divider()
                                resultBar
                            }
                        }
                    }
            } else {
                populatedCanvas
            }
        }
        // Keep the empty editor ready for Finder imports without exposing
        // selectable placeholder cells before its first photo is added.
        .onDrop(of: canInteract ? [UTType.fileURL.identifier] : [],
                isTargeted: nil, perform: receiveFileDrop)
        .overlay {
            EditorMaterialDestination(operation: .gridCollage, isActive: canInteract, library: projectLibrary) { urls in
                store.importURLs(urls, projectMode: .append, matchEmptyGrid: true)
            }
        }
        .allowsHitTesting(canInteract)
    }

    private var populatedCanvas: some View {
        GeometryReader { proxy in
            let viewport = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 34, dy: 30)
            let fitted = GridCollageLayoutEngine.fittedRect(
                aspectRatio: store.state.aspectRatio.value,
                in: viewport
            )
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard canInteract else { return }
                        store.selectSlot(nil)
                    }
                GridCollageCanvas(store: store,
                                  isActive: canInteract,
                                  dragPreview: dragPreview)
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)

                if canInteract, dragPreview == nil,
                   let slot = store.selectedSlot, slot.hasImage,
                   let rect = GridCollageLayoutEngine.layout(
                    state: store.state,
                    in: CGRect(origin: .zero, size: fitted.size)
                   ).slotRects[slot.id] {
                    selectedImageToolbar(slot)
                        .fixedSize()
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: SelectedImageToolbarSizePreferenceKey.self,
                                    value: geometry.size
                                )
                            }
                        }
                        .position(SelectedImageToolbarPlacement.position(
                            for: rect.offsetBy(dx: fitted.minX, dy: fitted.minY),
                            in: proxy.size,
                            toolbarSize: selectedToolbarSize
                        ))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .overlay {
                GridCollageInteractionReader(store: store, isActive: canInteract,
                                             canvasFrame: fitted, toolbarSize: selectedToolbarSize,
                                             panMode: panMode, panKey: panKey,
                                             dragPreview: $dragPreview)
            }
            .onPreferenceChange(SelectedImageToolbarSizePreferenceKey.self) { size in
                guard size.width > 0, size.height > 0 else { return }
                selectedToolbarSize = size
            }
        }
    }

    private func selectedImageToolbar(_ slot: CollageSlot) -> some View {
        HStack(spacing: 2) {
            SelectedImageToolbarButton(symbol: "crop", title: "裁剪与水印",
                                       hint: isPreparingCrop ? "正在读取完整图片…" : "裁剪图片或添加水印") {
                beginCrop(slot)
            }
            SelectedImageToolbarButton(symbol: "photo.badge.arrow.down", title: "替换照片",
                                       hint: "切换这一格的图片") { store.replacePhoto(for: slot.id) }
            SelectedImageToolbarButton(symbol: "arrow.counterclockwise", title: "重置取景",
                                       hint: "重置图片取景") { store.resetTransform(for: slot.id) }
            SelectedImageToolbarButton(symbol: "trash", title: "删除照片",
                                       hint: "删除照片，保留这个拼图格", destructive: true) {
                store.removePhoto(slot.id)
            }
            Rectangle()
                .fill(AppPalette.border)
                .frame(width: 1, height: 18)
                .padding(.horizontal, 4)
            SelectedImageToolbarMode(first: "完整", second: "铺满",
                                     selected: slot.fill == .contain ? 0 : 1) {
                store.setFill($0 == 0 ? .contain : .cover, for: slot.id)
            }
            .accessibilityLabel("照片填充方式")
            .help("照片在拼图格内完整显示或铺满")
        }
        .modifier(SelectedImageToolbarChrome())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("所选照片快捷操作")
    }

    private func requestSlotCountChange(_ count: Int) {
        switch store.setSlotCount(count) {
        case .changed, .unchanged:
            break
        case .confirmationRequired(let targetCount, let photos):
            pendingSlotRemoval = (targetCount, photos)
        case .rejected(let message):
            alertMessage = message
        }
    }

    private func confirmSlotCountChange(_ request: (targetCount: Int, photos: [GridCollagePhotoRemoval])) {
        let photoIDs = Set(request.photos.map(\.id))
        switch store.setSlotCount(request.targetCount, confirmingRemovalOf: photoIDs) {
        case .changed, .unchanged:
            pendingSlotRemoval = nil
        case .confirmationRequired(let targetCount, let photos):
            pendingSlotRemoval = (targetCount, photos)
        case .rejected(let message):
            pendingSlotRemoval = nil
            alertMessage = message
        }
    }

    private var templateSelector: some View {
        EditorSection("布局模板") {
            HStack {
                Text("\(store.slotCount) 格")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(store.availableTemplates) { template in
                    Button { store.selectTemplate(template) } label: {
                        VStack(spacing: 4) {
                            GridCollageTemplateThumbnail(rootNode: template.rootNode)
                                .frame(height: 54)
                            Text(template.name)
                                .font(.caption)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        .padding(5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(GridCollageTemplateButtonStyle(
                        selected: store.state.activeTemplateId == template.id
                    ))
                    .disabled(!canInteract)
                    .accessibilityLabel("拼图模板：\(template.name)")
                }
            }
            Text("拖动分割线可调整格子大小。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var showsResultBar: Bool {
        store.isLoading || isExporting || resultMessage != nil || store.pendingStatus != nil || store.status != nil
    }

    private var resultBar: some View {
        HStack(spacing: 10) {
            if store.isLoading || isExporting {
                ProgressView().controlSize(.small)
            } else if resultMessage != nil {
                Image(systemName: exportedURL == nil ? "info.circle" : "checkmark.circle.fill")
                    .foregroundStyle(exportedURL == nil ? Color.secondary : Color.green)
            }
            Text(store.pendingStatus ?? resultMessage ?? store.status ?? "")
                .font(.callout).lineLimit(2).textSelection(.enabled)
            Spacer()
            if let exportedURL {
                Button("在访达中查看") {
                    NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppPalette.background)
    }

    private func beginExport() {
        guard canInteract, store.photoCount > 0 else { return }
        let snapshot = store.state
        let configuration = ExportDraft.load(.gridCollage)
        guard let pixels = configuration.pixelValue else { return }
        let edge = configuration.edge
        let format: GridCollageExportFormat = configuration.png ? .png : .jpeg
        do {
            _ = try GridCollageRenderer.outputSize(for: snapshot, pixels: pixels, edge: edge)
        } catch {
            alertMessage = error.localizedDescription
            return
        }
        let projectContext = projectLibrary.captureExport(operation: .gridCollage,
                                                          sourceURLs: snapshot.orderedSlots.compactMap(\.imageURL))
        let panel = AppFilePanels.save(title: "导出标准拼图", fileName: "AoiStitcher-拼图.\(format.fileExtension)")
        panel.allowedContentTypes = [format.type]
        panel.directoryURL = AppPreferences.exportFolder()
        projectBridge.beginExport()
        panel.begin { response in
            defer { projectBridge.endExport() }
            guard response == .OK, let url = panel.url else { return }
            export(snapshot: snapshot, pixels: pixels, edge: edge,
                   format: format, projectContext: projectContext, to: url)
        }
    }

    private func beginCrop(_ slot: CollageSlot) {
        guard canInteract, slot.hasImage else { return }
        let photoID = slot.photoID
        isPreparingCrop = true
        Task { @MainActor in
            defer { isPreparingCrop = false }
            do {
                let item = try await store.makeCropItem(for: slot.id)
                guard isActive, store.state.slots[slot.id]?.photoID == photoID else { return }
                cropSession = GridCollageCropSession(slotID: slot.id, item: item)
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    private func export(snapshot: CollageState, pixels: Int, edge: ExportEdge, format: GridCollageExportFormat,
                        projectContext: ProjectExportContext?, to url: URL) {
        guard !isExporting else { return }
        projectBridge.observeGrid(store)
        store.isExporting = true
        let signature = ProjectCompositionSignature.grid(snapshot)
        projectBridge.beginExport()
        resultMessage = "正在导出拼图…"
        exportedURL = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<Void, Error> {
                try GridCollageRenderer.export(state: snapshot, pixels: pixels, edge: edge,
                                               format: format, to: url)
            }
            DispatchQueue.main.async {
                store.isExporting = false
                projectBridge.endExport()
                switch result {
                case .success:
                    lastExportDir = url.deletingLastPathComponent().path
                    projectBridge.didExport(operation: .gridCollage, signature: signature)
                    if let projectContext { projectLibrary.recordExport(projectContext, outputURL: url) }
                    exportedURL = url
                    resultMessage = "已导出：\(url.lastPathComponent)"
                case .failure(let error):
                    resultMessage = nil
                    alertMessage = AppUserFacingError.message(for: error, action: "导出")
                }
            }
        }
    }

    private func receiveFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canInteract, acceptsFileDrops else { return false }
        let generation = UUID()
        fileDropGeneration = generation
        return EditorFileDropContent.loadFileURLs(from: providers) { urls in
            guard acceptsFileDrops, fileDropGeneration == generation,
                  !store.isLoading, !store.isExporting, !urls.isEmpty else { return }
            store.importDroppedURLs(urls)
        }
    }

    private func receiveProjectImages() {
        guard !store.isLoading, !isExporting,
              let request = projectBridge.request, request.operation == .gridCollage else { return }
        projectBridge.observeGrid(store)
        store.importURLs(request.urls, projectMode: request.mode)
        projectBridge.consume(id: request.id)
    }
}

private struct GridCollageCanvas: View {
    @ObservedObject var store: GridCollageStore
    var isActive: Bool
    let dragPreview: GridCollageDragPreview?

    var body: some View {
        GeometryReader { proxy in
            let state = store.state
            let factor = proxy.size.width / 1000
            let layout = GridCollageLayoutEngine.layout(
                state: state,
                in: CGRect(origin: .zero, size: proxy.size)
            )
            ZStack(alignment: .topLeading) {
                Group {
                    if state.style.paperKind == .none {
                        TransparencyCheckerboard()
                    } else {
                        Color(nsColor: state.style.backgroundColor.nsColor)
                    }
                }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard isActive else { return }
                        store.selectSlot(nil)
                    }
                if let background = state.style.backgroundImage {
                    Image(nsImage: NSImage(cgImage: background, size: .zero))
                        .resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .allowsHitTesting(false)
                }
                ForEach(state.rootNode.slotIDs, id: \.self) { slotID in
                    if let slot = state.slots[slotID], let rect = layout.slotRects[slotID] {
                        GridCollageSlotView(
                            store: store,
                            slot: slot,
                            viewport: rect.size,
                            radius: min(state.style.borderRadius * factor, min(rect.width, rect.height) / 2),
                            isActive: isActive,
                            isDragged: dragPreview?.slot.id == slot.id,
                            isPanning: dragPreview?.isPan == true && dragPreview?.slot.id == slot.id,
                            isSwapTarget: dragPreview?.targetID == slot.id
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    }
                }
                ForEach(layout.dividers) { divider in
                    GridCollageDividerHandle(
                        store: store,
                        divider: divider,
                        isActive: isActive,
                        onBackgroundTap: clearSelection
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .coordinateSpace(name: "aoipic-grid-canvas")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("标准拼图画布")
    }

    private func clearSelection() {
        guard isActive else { return }
        store.selectSlot(nil)
    }
}

private struct GridCollageSlotView: View {
    @ObservedObject var store: GridCollageStore
    let slot: CollageSlot
    let viewport: CGSize
    let radius: CGFloat
    let isActive: Bool
    let isDragged: Bool
    let isPanning: Bool
    let isSwapTarget: Bool

    @State private var isHovered = false
    @State private var isDropTarget = false
    @State private var dropGeneration = UUID()
    @State private var acceptsDrops = false

    private var isSelected: Bool { store.state.selectedSlotId == slot.id }

    var body: some View {
        ZStack {
            if !slot.hasImage {
                RoundedRectangle(cornerRadius: radius)
                    .fill(AppPalette.background.opacity(0.55))
            }

            if slot.hasImage {
                GridCollagePhoto(slot: slot, viewport: viewport, active: isActive && !isDragged && !isPanning)
                    .opacity(isPanning ? 0 : (isDragged ? 0.22 : 1))
            } else if store.photoCount > 0 {
                VStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.title3.weight(.medium))
                    Text("添加照片")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }

            if isDropTarget || isSwapTarget {
                RoundedRectangle(cornerRadius: radius)
                    .fill(AppPalette.accent.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: radius).stroke(AppPalette.accent, lineWidth: 2))
                    .allowsHitTesting(false)
            }

            if isSwapTarget {
                Label("交换到这里", systemImage: "arrow.left.arrow.right")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(AppPalette.surface, in: Capsule())
                    .allowsHitTesting(false)
            }

            if isSelected {
                RoundedRectangle(cornerRadius: radius)
                    .stroke(AppPalette.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            } else if isHovered {
                RoundedRectangle(cornerRadius: radius)
                    .stroke(AppPalette.accent.opacity(0.62), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .contentShape(Rectangle())
        .onTapGesture {
            guard isActive else { return }
            store.selectSlot(slot.id)
            if !slot.hasImage && isActive && !store.isLoading {
                store.importPhotos(into: slot.id)
            }
        }
        .onDrop(of: isActive ? [UTType.fileURL.identifier] : [],
                isTargeted: $isDropTarget, perform: receiveDrop)
        .onHover { hovering in
            isHovered = hovering
            guard isActive else { return }
            if hovering {
                slot.hasImage ? NSCursor.openHand.set() : NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onAppear { acceptsDrops = isActive }
        .onDisappear {
            acceptsDrops = false
            dropGeneration = UUID()
        }
        .onChange(of: isActive) { _, active in
            acceptsDrops = active
            dropGeneration = UUID()
        }
        .onChange(of: store.state.activeTemplateId) { _, _ in dropGeneration = UUID() }
        .onChange(of: slot.photoID) { _, _ in dropGeneration = UUID() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(slot.hasImage ? slot.name : "空白图片格")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        guard isActive, acceptsDrops, !store.isLoading,
              let targetSlot = store.state.slots[slot.id] else { return false }
        let targetPhotoID = targetSlot.photoID
        let generation = UUID()
        dropGeneration = generation
        let templateID = store.state.activeTemplateId
        return EditorFileDropContent.loadFileURLs(from: providers) { urls in
            guard isCurrentDrop(generation, templateID: templateID, targetPhotoID: targetPhotoID),
                  !urls.isEmpty else { return }
            store.selectSlot(slot.id)
            store.importDroppedURLs(urls, into: slot.id)
        }
    }

    private func isCurrentDrop(_ generation: UUID, templateID: String, targetPhotoID: UUID) -> Bool {
        // State-backed lifetime and identity checks remain current even when
        // a provider finishes after the originating View value is obsolete.
        guard acceptsDrops, dropGeneration == generation, !store.isLoading,
              store.state.activeTemplateId == templateID,
              store.state.slots[slot.id] != nil else { return false }
        return store.state.slots[slot.id]?.photoID == targetPhotoID
    }
}

private struct GridCollagePhoto: View {
    let slot: CollageSlot
    let viewport: CGSize
    let active: Bool

    var body: some View {
        ZStack {
            if let image = slot.previewImage ?? slot.image {
                let rect = GridCollageLayoutEngine.imageRect(
                    imageSize: CGSize(width: image.width, height: image.height),
                    viewport: CGRect(origin: .zero, size: viewport),
                    transform: slot.transform, fill: slot.fill
                )
                AdaptivePhoto(base: image, url: active ? (slot.editedImageURL ?? slot.imageURL) : nil,
                              revision: slot.editedImageURL == nil ? slot.sourceRevision : nil,
                              token: slot.photoID, frame: rect, visible: CGRect(origin: .zero, size: viewport))
            }
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
    }
}

private struct GridCollageDividerHandle: View {
    @ObservedObject var store: GridCollageStore
    let divider: GridCollageDivider
    let isActive: Bool
    let onBackgroundTap: () -> Void

    @State private var isHovered = false
    @State private var lastTranslation: CGFloat = 0
    @State private var didDrag = false

    private var isHorizontalSplit: Bool { divider.direction == .horizontal }

    var body: some View {
        let hitWidth = isHorizontalSplit ? 22 : divider.containerRect.width
        let hitHeight = isHorizontalSplit ? divider.containerRect.height : 22
        ZStack {
            Rectangle().fill(Color.clear)
            Capsule()
                .fill(isHovered ? AppPalette.accent : Color.white.opacity(0.82))
                .frame(width: isHorizontalSplit ? 3 : min(52, max(24, hitWidth * 0.12)),
                       height: isHorizontalSplit ? min(52, max(24, hitHeight * 0.12)) : 3)
                .shadow(color: .black.opacity(0.24), radius: 2)
                .opacity(isHovered || lastTranslation != 0 ? 1 : 0)
        }
        .frame(width: max(1, hitWidth), height: max(1, hitHeight))
        // Keep interactions on this narrow hit area. Positioning first would
        // expose the surrounding canvas-sized layout frame to hit testing.
        .contentShape(Rectangle())
        .allowsHitTesting(isActive)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("aoipic-grid-canvas"))
            .onChanged { value in
                guard isActive else { return }
                let translation = isHorizontalSplit ? value.translation.width : value.translation.height
                guard didDrag || abs(translation) > 3 else { return }
                didDrag = true
                let delta = translation - lastTranslation
                if abs(delta) > 0.05 {
                    store.resizeDivider(divider, delta: delta)
                    lastTranslation = translation
                }
            }
            .onEnded { _ in
                if !didDrag { onBackgroundTap() }
                didDrag = false
                lastTranslation = 0
            })
        .onHover { hovering in
            isHovered = hovering
            guard isActive else { return }
            if hovering {
                isHorizontalSplit ? NSCursor.resizeLeftRight.set() : NSCursor.resizeUpDown.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .accessibilityElement()
        .accessibilityLabel(isHorizontalSplit ? "左右拖动以调整分割线" : "上下拖动以调整分割线")
        .position(x: divider.rect.midX, y: divider.rect.midY)
    }
}

private struct GridCollageTemplateThumbnail: View {
    let rootNode: SplitNode

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let layout = GridCollageLayoutEngine.layout(rootNode: rootNode, in: bounds, gap: 2)
            Canvas { context, size in
                let colors: [Color] = [
                    AppPalette.accent.opacity(0.72),
                    AppPalette.accent.opacity(0.48),
                    Color.secondary.opacity(0.4),
                    AppPalette.accent.opacity(0.3)
                ]
                for (index, slotID) in rootNode.slotIDs.enumerated() {
                    guard let rect = layout.slotRects[slotID] else { continue }
                    let path = Path(roundedRect: rect, cornerRadius: 2)
                    context.fill(path, with: .color(colors[index % colors.count]))
                }
            }
            .background(AppPalette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .accessibilityHidden(true)
    }
}

private struct GridCollageTemplateButtonStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? AppPalette.accent.opacity(0.1) : Color.clear)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(selected ? AppPalette.accent : Color.clear, lineWidth: 1.5)
            }
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private extension CollageColor {
    init(_ color: NSColor) {
        let color = color.usingColorSpace(.deviceRGB) ?? .white
        self.init(red: color.redComponent, green: color.greenComponent,
                  blue: color.blueComponent, alpha: color.alphaComponent)
    }

    var nsColor: NSColor {
        NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha)
    }
}
