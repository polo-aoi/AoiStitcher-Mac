import SwiftUI
import UniformTypeIdentifiers
import AppKit
import Combine

/// Pointer-only changes update the small floating preview, not the editor/sidebar.
private final class LongStitchDragDisplay: ObservableObject {
    @Published var center = CGPoint.zero
    var pointerLocation: NSPoint?
    var insertionCenters: [CGFloat] = []
}

private struct LongStitchFloatingPhoto: View {
    @ObservedObject var display: LongStitchDragDisplay
    let image: NSImage
    let size: CGSize

    var body: some View {
        Image(nsImage: image).resizable().scaledToFit()
            .frame(width: size.width, height: size.height)
            .overlay { Rectangle().strokeBorder(AppPalette.accent, lineWidth: 2) }
            .position(display.center)
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
    }
}

// ==========================================
// 2. 主界面
// ==========================================
/// Decode in selection order off the main thread. A failed batch cannot partially
/// replace the current composition, including when the user adds from Finder.
nonisolated struct LongStitchImageBatch {
    let images: [CanvasLoadedImage]
    let failedNames: [String]

    init(_ urls: [URL]) {
        var loaded: [CanvasLoadedImage] = []
        var failed: [String] = []
        for url in urls {
            let image: CanvasLoadedImage? = autoreleasepool {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                return CanvasImageLoader.loadPhoto(url, maximum: 768)
            }
            if let image { loaded.append(image) }
            else { failed.append(url.lastPathComponent) }
        }
        images = failed.isEmpty ? loaded : []
        failedNames = failed
    }

    var failureMessage: String? {
        guard !failedNames.isEmpty else { return nil }
        let names = failedNames.prefix(3).joined(separator: "、")
        let suffix = failedNames.count > 3 ? "等 \(failedNames.count) 张照片" : ""
        return "无法读取 \(names)\(suffix)。本次未导入，原有长图保持不变。"
    }

    @MainActor func items() -> [StitchItem] {
        images.map { loaded in
            StitchItem(url: loaded.url, image: NSImage(cgImage: loaded.image, size: loaded.size), source: loaded.source)
        }
    }
}

struct LongStitchView: View {
    var isActive: Bool = true
    var chooseReplacement: (URL) -> URL? = { currentURL in
        let panel = AppFilePanels.open(title: "替换照片", prompt: "替换照片")
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.directoryURL = currentURL.deletingLastPathComponent()
        return panel.runModal() == .OK ? panel.url : nil
    }
    @EnvironmentObject private var projectLibrary: ProjectLibraryStore
    @EnvironmentObject private var projectBridge: ProjectEditorBridge
    @State private var images: [StitchItem] = []
    @State private var projectImportInProgress = false
    @State private var localImportCount = 0
    @State private var acceptsFileDrops = false
    @State private var fileDropGeneration = UUID()
    @ObservedObject var preferences = LongStitchPreferences.shared

    @AppStorage("colorSchemeStyle") private var colorSchemeStyle = AppPreferences.defaultTheme
    @AppStorage(AppPreferences.lastExportFolderKey) private var lastExportDir: String = ""
    @AppStorage("longStitchPanHintSeen.v1") private var panHintSeen = false

    @State private var editingItem: StitchItem?
    @State private var hostingScrollView: NSScrollView?
    @State private var viewportCoordinateView: NSView?
    @State private var canvasCoordinateView: NSView?
    @State private var canvasScale: CGFloat = 1.0
    @State private var pendingContentAnchor: CGPoint?
    @State private var settingsViewportUpdateScheduled = false

    @State private var isPanKeyPressed = false
    @State private var isPanMouseSequenceActive = false
    @State private var panStartPoint: NSPoint?
    @State private var panStartOrigin: NSPoint?
    @State private var rightPress: LongStitchRightPress?
    @State private var isPanHintHighlighted = false
    @State private var eventMonitor: Any?
    @State private var dragCandidateID: UUID?
    @State private var dragStartLocation: NSPoint?
    @State private var draggedItemID: UUID?
    @State private var dragClickOffsetInCanvas: CGFloat = 0
    @State private var dragPointerOffset: CGSize = .zero
    @State private var dragInsertionIndex: Int?
    @State private var dragDisplay = LongStitchDragDisplay()
    @State private var dragPreviewSize: CGSize = .zero
    @State private var dragAutoScrollTimer: Timer?
    @State private var selectedImageID: UUID?
    @State private var selectedWatermarkEdge: LongStitchEdge?
    @State private var watermarkEditorRequestID: UUID?
    @State private var watermarkFrames: [LongStitchEdge: CGRect] = [:]
    @State private var watermarkDrag: LongStitchWatermarkDrag?
    @State private var photoFrames: [UUID: CGRect] = [:]
    @State private var toolbarCoordinateView: NSView?
    @State private var selectedToolbarSize = CGSize(width: 115, height: 36)

    @State private var isExporting = false
    @State private var exportSucceeded = false
    @State private var showingExportAlert = false
    @State private var exportAlertTitle = ""
    @State private var exportAlertMessage = ""

    private var canImportDroppedImages: Bool {
        isActive && editingItem == nil && !projectImportInProgress
            && localImportCount == 0 && !isExporting && projectBridge.request == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                EditorToolbar {
                    Text("\(images.count) 张照片").font(.callout).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 0)
                    LongStitchNavigationHint(input: settings.interaction)
                    .font(.caption.weight(isPanHintHighlighted ? .semibold : .regular))
                    .foregroundStyle(isPanHintHighlighted ? AppPalette.accent : Color.secondary)
                    .animation(.easeInOut(duration: 0.25), value: isPanHintHighlighted)
                    .task(id: images.isEmpty) {
                        guard !images.isEmpty, !panHintSeen else { return }
                        panHintSeen = true
                        isPanHintHighlighted = true
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled else { return }
                        isPanHintHighlighted = false
                    }
                    Button(action: fitToScreen) { Label("适合窗口", systemImage: "viewfinder") }
                        .fixedSize().help("将画布放回窗口中心")
                    Text(canvasScale < 0.01 ? String(format: "%.1f%%", canvasScale * 100) : "\(Int(canvasScale * 100))%").font(.callout.monospacedDigit()).frame(width: 48)
                }
                Divider()
                GeometryReader { viewport in
                    let entries = canvasEntries
                    let layout = canvasLayout
                    ZStack(alignment: .topLeading) {
                        AppPalette.surface
                        LongStitchViewport(canvasSize: layout.canvasSize,
                                           scrollView: $hostingScrollView,
                                           scale: $canvasScale,
                                           onViewportChange: refreshCanvasGeometry) {
                            ZStack {
                                if !images.isEmpty {
                                    stitchCanvas(entries: entries, layout: layout)
                                }
                            }
                        }
                        if images.isEmpty {
                            EditorEmptyState()
                                .frame(width: viewport.size.width, height: viewport.size.height)
                        }

                        if draggedItemID == nil,
                           let item = images.first(where: { $0.id == selectedImageID }),
                           let frame = photoFrames[item.id],
                           frame.intersects(CGRect(origin: .zero, size: viewport.size)) {
                            selectedImageToolbar(item)
                                .fixedSize()
                                .background { LongStitchViewportReader(view: $toolbarCoordinateView) }
                                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                                    if size.width > 0, size.height > 0 { selectedToolbarSize = size }
                                }
                                .position(SelectedImageToolbarPlacement.position(
                                    for: frame,
                                    in: viewport.size,
                                    toolbarSize: selectedToolbarSize
                                ))
                        }

                        if let edge = selectedWatermarkEdge,
                           let frame = watermarkFrames[edge],
                           frame.intersects(CGRect(origin: .zero, size: viewport.size)) {
                            LongStitchWatermarkSelection(rect: frame)
                        }

                        if let draggedItemID,
                           let item = images.first(where: { $0.id == draggedItemID }),
                           dragPreviewSize.width > 0 {
                            LongStitchFloatingPhoto(display: dragDisplay, image: item.displayImage,
                                                    size: dragPreviewSize)
                                .zIndex(10)
                                .allowsHitTesting(false)
                                .transaction { $0.animation = nil }
                        }
                    }
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .clipped()
                    .background { LongStitchViewportReader(view: $viewportCoordinateView) }
                    .onChange(of: viewport.size) { _, _ in refreshCanvasGeometry() }
                    .onChange(of: canvasCoordinateView) { _, _ in refreshCanvasGeometry() }
                    .onChange(of: viewportCoordinateView) { _, _ in refreshCanvasGeometry() }
                }
                // Hidden workspaces stay mounted. Remove their file types so
                // they cannot claim Finder drags above the visible editor.
                .onDrop(of: canImportDroppedImages ? [UTType.fileURL.identifier] : [],
                        isTargeted: nil, perform: receiveFileDrop)
                .overlay {
                    EditorMaterialDestination(operation: .longStitch, isActive: canImportDroppedImages,
                                              library: projectLibrary) { urls in
                        if !projectBridge.send(operation: .longStitch, urls: urls) {
                            showImportError("长图正在处理，请稍后再拖入照片。")
                        }
                    }
                }
                .allowsHitTesting(isActive)
            }
            .onAppear { if isActive { setupEventMonitor() } }
            .onDisappear(perform: removeEventMonitor)
            .onChange(of: isActive) { _, active in
                if active { setupEventMonitor() } else { removeEventMonitor() }
            }
            Divider()
            VStack(spacing: 0) {
                EditorSidebarHeader {
                    Button(action: importPhotos) {
                        Label("添加照片", systemImage: "photo.badge.plus").frame(maxWidth: .infinity)
                    }.buttonStyle(.appPrimary).help("添加照片")
                        .disabled(!canImportDroppedImages)
                }
                Divider()
                LongStitchSidebar(preferences: preferences,
                                  selectedWatermarkEdge: $selectedWatermarkEdge,
                                  canvasLayout: images.isEmpty ? nil : canvasLayout,
                                  onLocateWatermark: locateWatermark,
                                  watermarkEditorRequestID: watermarkEditorRequestID)
                    .frame(maxHeight: .infinity)
                Divider()
                EditorActionBar(isExporting: isExporting, disabled: images.isEmpty || !canImportDroppedImages,
                                requiresClearConfirmation: projectBridge.status(for: .longStitch).hasUnexportedChanges,
                                clear: clearCanvas, export: exportFinalImage,
                                settingsControl: EditorSettingsPanelButton(
                                    isEnabled: canImportDroppedImages,
                                    contentRevision: "\(images.map(\.displayAspect))",
                                    panelSize: CGSize(width: 360, height: 340),
                                    content: { dismiss in
                                        ExportSettingsView(workspace: .longStitch, preferences: preferences,
                                                                     aspects: images.map(\.displayAspect),
                                                                     onDone: dismiss)
                                    }))
            }
            .frame(width: EditorStyle.sidebarWidth)
            .background(AppPalette.background)
        }
        .preferredColorScheme(AppPalette.preferredScheme(colorSchemeStyle))
        .onReceive(projectBridge.$request) { request in
            guard request?.operation == .longStitch else { return }
            DispatchQueue.main.async { receiveProjectImages() }
        }
        .onAppear {
            acceptsFileDrops = canImportDroppedImages
            publishProjectStatus()
        }
        .onDisappear {
            acceptsFileDrops = false
            fileDropGeneration = UUID()
            publishProjectStatus()
        }
        .onChange(of: canImportDroppedImages) { _, canImport in
            acceptsFileDrops = canImport
            fileDropGeneration = UUID()
        }
        .onChange(of: projectSignature) { _, _ in publishProjectStatus() }
        .onChange(of: projectImportInProgress) { _, importing in
            publishProjectStatus()
            if !importing { receiveProjectImages() }
        }
        .onChange(of: localImportCount) { _, count in
            publishProjectStatus()
            if count == 0 { receiveProjectImages() }
        }
        .onChange(of: isExporting) { _, exporting in
            publishProjectStatus()
            if !exporting { receiveProjectImages() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            finishCanvasDrag()
            finishWatermarkDrag()
            finishRightMousePan()
            setPanKeyPressed(false)
            isPanMouseSequenceActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  window === hostingScrollView?.window else { return }
            finishCanvasDrag()
            finishWatermarkDrag()
            finishRightMousePan()
            setPanKeyPressed(false)
            isPanMouseSequenceActive = false
        }
        .onReceive(preferences.$settings) { next in
            captureContentAnchor(before: next)
            publishProjectStatus(settings: next.sanitized())
        }
        .onChange(of: preferences.settings) { old, new in
            let aspects = images.map(\.displayAspect)
            let oldLayout = LongStitchLayout(aspects: aspects, settings: old)
            let newLayout = LongStitchLayout(aspects: aspects, settings: new)
            let layoutChanged = oldLayout.photoRects != newLayout.photoRects || oldLayout.canvasSize != newLayout.canvasSize
            if layoutChanged, dragCandidateID != nil { finishCanvasDrag() }
            if layoutChanged { finishWatermarkDrag() }
            if let edge = selectedWatermarkEdge,
               (!new[edge].isEnabled || !new[edge].usesWatermark || new[edge].watermarkID == nil || new[edge].size <= 0) {
                selectedWatermarkEdge = nil
                finishWatermarkDrag()
            }
            if old.interaction != new.interaction || layoutChanged {
                finishRightMousePan()
                setPanKeyPressed(false)
            }
            if old.direction != new.direction ||
                old.exportEdge != new.exportEdge ||
                (new.validatedExportPixels != nil && old.validatedExportPixels != new.validatedExportPixels) {
                finishCanvasDrag()
                setPanKeyPressed(false)
                pendingContentAnchor = nil
                DispatchQueue.main.async { fitToScreen() }
                return
            }
            guard layoutChanged, !settingsViewportUpdateScheduled else { return }
            settingsViewportUpdateScheduled = true
            DispatchQueue.main.async {
                settingsViewportUpdateScheduled = false
                restoreContentAnchor()
            }
        }
        .onChange(of: selectedWatermarkEdge) { _, new in
            if let drag = watermarkDrag, drag.edge != new { finishWatermarkDrag() }
            if new != nil { selectedImageID = nil }
        }
        .onChange(of: editingItem?.id) { _, new in
            if new != nil {
                finishCanvasDrag()
                finishWatermarkDrag()
                finishRightMousePan()
                setPanKeyPressed(false)
                isPanMouseSequenceActive = false
            }
        }
        .sheet(item: $editingItem) { item in
            CropEditorView(item: item) { updated in
                if let index = images.firstIndex(where: { $0.id == updated.id }) {
                    var saved = updated
                    saved.image = images[index].image
                    images[index] = saved
                }
                editingItem = nil
            } onCancel: { editingItem = nil }.id(item.id)
        }
        .alert(exportAlertTitle, isPresented: $showingExportAlert) {
            if exportSucceeded && !projectBridge.status(for: .longStitch).hasUnexportedChanges {
                Button("保留画布", role: .cancel) {}
                Button("清空画布", role: .destructive, action: clearCanvas)
            } else { Button("确定") {} }
        } message: { Text(exportAlertMessage) }
    }

    private var canvasEntries: [LongStitchCanvasEntry] {
        guard let draggedItemID,
              let item = images.first(where: { $0.id == draggedItemID }),
              let dragInsertionIndex else {
            return images.map { LongStitchCanvasEntry(item: $0, isPlaceholder: false) }
        }
        var entries = images.filter { $0.id != draggedItemID }
            .map { LongStitchCanvasEntry(item: $0, isPlaceholder: false) }
        entries.insert(LongStitchCanvasEntry(item: item, isPlaceholder: true),
                       at: min(max(0, dragInsertionIndex), entries.count))
        return entries
    }

    private var settings: LongStitchSettings { preferences.settings.sanitized() }

    private var canvasLayout: LongStitchLayout {
        LongStitchLayout(aspects: canvasEntries.map { $0.item.displayAspect }, settings: settings)
    }

    private func axisCoordinate(_ point: CGPoint) -> CGFloat {
        settings.direction.isVertical ? point.y : point.x
    }

    private func axisLength(_ size: CGSize) -> CGFloat {
        settings.direction.isVertical ? size.height : size.width
    }

    private func stitchCanvas(entries: [LongStitchCanvasEntry], layout: LongStitchLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Color.white
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let rect = layout.photoRects[index]
                canvasEntryView(entry, size: rect.size)
                    .position(x: rect.midX, y: rect.midY)
            }
            ForEach(LongStitchEdge.allCases) { edge in
                if settings[edge].isEnabled, settings[edge].usesWatermark,
                   let watermark = preferences.watermark(for: edge),
                   let region = layout.marginRects[edge], region.width > 0, region.height > 0 {
                    let rect = LongStitchLayout.watermarkRect(
                        imageSize: watermark.size, in: region,
                        contentShortEdge: min(layout.contentRect.width, layout.contentRect.height),
                        margin: settings[edge]
                    )
                    Image(nsImage: watermark).resizable().scaledToFit()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: layout.canvasSize.width, height: layout.canvasSize.height)
        .clipped()
        .overlay { Rectangle().stroke(Color.black.opacity(0.12), lineWidth: 1 / max(0.001, canvasScale)) }
        .background { LongStitchViewportReader(view: $canvasCoordinateView) }
    }

    @ViewBuilder private func canvasEntryView(_ entry: LongStitchCanvasEntry, size: CGSize) -> some View {
        if entry.isPlaceholder {
            Rectangle()
                .fill(AppPalette.accent.opacity(0.08))
                .overlay {
                    Rectangle().strokeBorder(AppPalette.accent.opacity(0.7),
                        style: StrokeStyle(lineWidth: 2 / max(0.001, canvasScale),
                                           dash: [8 / max(0.001, canvasScale)]))
                }
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
        } else {
            ZStack {
                if let source = entry.item.source, entry.item.croppedImage == nil,
                   let base = entry.item.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let frame = photoFrames[entry.id] ?? .zero
                    let screen = viewportCoordinateView?.bounds ?? .zero
                    let visible = screen.offsetBy(dx: -frame.minX, dy: -frame.minY)
                        .applying(.init(scaleX: 1 / max(canvasScale, 0.001), y: 1 / max(canvasScale, 0.001)))
                    AdaptivePhoto(base: base, url: isActive && !frame.isEmpty ? source.url : nil,
                                  revision: source.revision, token: entry.id,
                                  frame: CGRect(origin: .zero, size: size), visible: visible, magnification: canvasScale)
                } else {
                    Image(nsImage: entry.item.displayImage).resizable().scaledToFit()
                }
                if selectedImageID == entry.id {
                    Rectangle()
                        .strokeBorder(AppPalette.accent, lineWidth: 2 / max(0.001, canvasScale))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
        }
    }

    private func selectedImageToolbar(_ item: StitchItem) -> some View {
        HStack(spacing: 2) {
            SelectedImageToolbarButton(symbol: "crop", title: "裁剪与水印",
                                       hint: "裁剪图片或添加水印") {
                guard canImportDroppedImages else { return }
                localImportCount += 1
                Task {
                    defer { localImportCount -= 1 }
                    do {
                        let original = try await item.forEditing()
                        if images.contains(where: { $0.id == item.id }) { editingItem = original }
                    } catch {
                        exportSucceeded = false
                        exportAlertTitle = "无法读取原片"
                        exportAlertMessage = error.localizedDescription
                        showingExportAlert = true
                    }
                }
            }
            SelectedImageToolbarButton(symbol: "photo.badge.arrow.down", title: "替换照片",
                                       hint: "切换图片") { replacePhoto(item) }
            SelectedImageToolbarButton(symbol: "trash", title: "删除照片",
                                       hint: "从拼图中删除图片", destructive: true) { removePhoto(item) }
        }
        .modifier(SelectedImageToolbarChrome())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("所选照片快捷操作")
    }

    private func clearCanvas() {
        finishCanvasDrag()
        finishWatermarkDrag()
        finishRightMousePan()
        setPanKeyPressed(false)
        isPanMouseSequenceActive = false
        selectedWatermarkEdge = nil
        watermarkFrames = [:]
        images.removeAll()
        selectedImageID = nil
        photoFrames = [:]
        hostingScrollView?.magnification = 1
    }

    private func finishCanvasDrag(commit: Bool = false) {
        stopDragAutoScroll()
        // The real order changes only on release. The preview already reserves this exact slot.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if commit, let draggedItemID,
               let from = images.firstIndex(where: { $0.id == draggedItemID }),
               let insertionIndex = dragInsertionIndex {
                let target = min(max(0, insertionIndex), images.count - 1)
                if from != target {
                    let item = images.remove(at: from)
                    images.insert(item, at: target)
                }
            }
            dragCandidateID = nil
            dragStartLocation = nil
            draggedItemID = nil
            dragInsertionIndex = nil
            dragClickOffsetInCanvas = 0
            dragPointerOffset = .zero
            dragPreviewSize = .zero
            dragDisplay.pointerLocation = nil
            dragDisplay.insertionCenters = []
        }
    }

    private func removePhoto(_ item: StitchItem) {
        finishCanvasDrag()
        images.removeAll { $0.id == item.id }
        if selectedImageID == item.id { selectedImageID = nil }
    }

    private func replacePhoto(_ item: StitchItem) {
        guard canImportDroppedImages, let url = chooseReplacement(item.url) else { return }
        localImportCount += 1
        publishProjectStatus()
        Task {
            let batch = await Task.detached(priority: .userInitiated) { LongStitchImageBatch([url]) }.value
            localImportCount = max(0, localImportCount - 1)
            defer { publishProjectStatus() }
            if let failure = batch.failureMessage { showImportError(failure); return }
            guard let index = images.firstIndex(where: { $0.id == item.id }),
                  let replacement = batch.items().first else { return }
            withAnimation { images[index] = replacement }
            selectedImageID = replacement.id
        }
    }

    private func showImportError(_ message: String) {
        exportSucceeded = false
        exportAlertTitle = "导入提醒"
        exportAlertMessage = message
        showingExportAlert = true
    }

    private func importPhotos() {
        guard canImportDroppedImages else { return }
        let panel = AppFilePanels.open(title: "导入长图照片", prompt: "导入照片")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        if !projectBridge.send(operation: .longStitch, urls: panel.urls) {
            showImportError("正在处理其他照片，请稍后再试。")
        }
    }

    private func fitToScreen() {
        guard editingItem == nil, draggedItemID == nil, watermarkDrag == nil,
              !images.isEmpty, let scrollView = hostingScrollView else { return }
        let size = canvasLayout.canvasSize
        let target = min(1, max(0.001, min((scrollView.contentSize.width - 48) / size.width,
                                          (scrollView.contentSize.height - 48) / size.height)))
        if let docRect = scrollView.documentView?.bounds {
            LongStitchViewportNavigation.setScale(target, in: scrollView,
                                                  anchor: CGPoint(x: docRect.midX, y: docRect.midY))
        }
    }

    private func locateWatermark(_ edge: LongStitchEdge) {
        guard let scrollView = hostingScrollView, let document = scrollView.documentView,
              let canvasCoordinateView, let geometry = watermarkGeometry(for: edge) else { return }
        finishCanvasDrag()
        finishWatermarkDrag()
        selectedWatermarkEdge = edge
        selectedImageID = nil
        // A deliberate focus action fits the logo with enough context to manipulate its handles.
        let rect = geometry.rect
        let target = min(4, max(0.001, min((scrollView.contentSize.width - 120) / max(1, rect.width),
                                          (scrollView.contentSize.height - 120) / max(1, rect.height))))
        let anchor = canvasCoordinateView.convert(CGPoint(x: rect.midX, y: rect.midY), to: document)
        LongStitchViewportNavigation.setScale(target, in: scrollView, anchor: anchor)
        refreshCanvasGeometry()
    }

    private func watermarkGeometry(for edge: LongStitchEdge) -> (rect: CGRect, region: CGRect, imageSize: CGSize)? {
        let margin = settings[edge]
        let layout = canvasLayout
        guard !images.isEmpty, margin.isEnabled, margin.usesWatermark,
              let image = preferences.watermark(for: edge),
              let region = layout.marginRects[edge], region.width > 0, region.height > 0 else { return nil }
        let rect = LongStitchLayout.watermarkRect(imageSize: image.size, in: region,
            contentShortEdge: min(layout.contentRect.width, layout.contentRect.height), margin: margin)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return (rect, region, image.size)
    }

    private func beginWatermarkDrag(edge: LongStitchEdge, corner: LongStitchWatermarkCorner?,
                                    event: NSEvent) {
        guard let canvasCoordinateView, let geometry = watermarkGeometry(for: edge) else { return }
        finishCanvasDrag()
        selectedImageID = nil
        selectedWatermarkEdge = edge
        watermarkEditorRequestID = UUID()
        watermarkDrag = LongStitchWatermarkDrag(edge: edge, corner: corner,
            originalMargin: settings[edge], startRect: geometry.rect, region: geometry.region,
            imageSize: geometry.imageSize,
            startPoint: canvasCoordinateView.convert(event.locationInWindow, from: nil))
        NSCursor.closedHand.set()
    }

    private func updateWatermarkDrag(atWindowPoint point: CGPoint) {
        guard var drag = watermarkDrag, let canvasCoordinateView,
              preferences.settings[drag.edge].watermarkID == drag.originalMargin.watermarkID else { return }
        let current = canvasCoordinateView.convert(point, from: nil)
        if !drag.hasMoved {
            let distance = hypot(current.x - drag.startPoint.x, current.y - drag.startPoint.y)
                * (hostingScrollView?.magnification ?? 1)
            guard distance >= 2 else { return }
            drag.hasMoved = true
            watermarkDrag = drag
        }
        let rect: CGRect
        if let corner = drag.corner {
            rect = LongStitchWatermarkGeometry.resizedRect(from: drag.startRect, corner: corner,
                startPoint: drag.startPoint, currentPoint: current, in: drag.region)
        } else {
            rect = LongStitchWatermarkGeometry.movedRect(from: drag.startRect,
                startPoint: drag.startPoint, currentPoint: current, in: drag.region)
        }
        let values = LongStitchWatermarkGeometry.parameters(for: rect, imageSize: drag.imageSize, in: drag.region)
        var next = preferences.settings
        next[drag.edge].watermarkScale = values.scale
        next[drag.edge].offsetX = drag.region.width - rect.width > 0.000_001
            ? values.offsetX : drag.originalMargin.offsetX
        next[drag.edge].offsetY = drag.region.height - rect.height > 0.000_001
            ? values.offsetY : drag.originalMargin.offsetY
        if next != preferences.settings { preferences.settings = next }
        refreshCanvasGeometry()
    }

    private func finishWatermarkDrag(cancelled: Bool = false) {
        guard let drag = watermarkDrag else { return }
        if cancelled, preferences.settings[drag.edge].watermarkID == drag.originalMargin.watermarkID {
            var next = preferences.settings
            next[drag.edge] = drag.originalMargin
            preferences.settings = next
        }
        watermarkDrag = nil
        NSCursor.arrow.set()
    }

    /// Published settings arrive before assignment, while the native view tree
    /// still represents the old layout. Capture once for a coalesced update.
    private func captureContentAnchor(before next: LongStitchSettings) {
        guard pendingContentAnchor == nil, !images.isEmpty,
              let canvasCoordinateView, let scrollView = hostingScrollView,
              canvasCoordinateView.window === scrollView.window else { return }
        let current = preferences.settings
        guard current.direction == next.direction,
              current.exportEdge == next.exportEdge,
              current.validatedExportPixels == next.validatedExportPixels else { return }
        let aspects = images.map(\.displayAspect)
        let oldLayout = LongStitchLayout(aspects: aspects, settings: current)
        let nextLayout = LongStitchLayout(aspects: aspects, settings: next)
        guard oldLayout.photoRects != nextLayout.photoRects || oldLayout.canvasSize != nextLayout.canvasSize else { return }
        let clip = scrollView.contentView
        let center = NSPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        let anchor = canvasCoordinateView.convert(center, from: clip)
        pendingContentAnchor = CGPoint(x: anchor.x - oldLayout.contentRect.minX,
                                       y: anchor.y - oldLayout.contentRect.minY)
    }

    private func restoreContentAnchor() {
        defer { pendingContentAnchor = nil }
        guard let anchor = pendingContentAnchor,
              let scrollView = hostingScrollView, let canvasCoordinateView else { return }
        scrollView.layoutSubtreeIfNeeded()
        let origin = canvasLayout.contentRect.origin
        let point = canvasCoordinateView.convert(NSPoint(x: origin.x + anchor.x, y: origin.y + anchor.y),
                                                to: scrollView.contentView)
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.x += point.x - bounds.midX
        bounds.origin.y += point.y - bounds.midY
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
        refreshCanvasGeometry()
    }

    private func exportFinalImage() {
        guard editingItem == nil, !images.isEmpty, !isExporting,
              !projectImportInProgress, localImportCount == 0 else { return }
        guard settings.validatedExportPixels != nil else {
            exportSucceeded = false; exportAlertTitle = "导出设置有误"
            exportAlertMessage = "\(settings.exportEdge.title)像素需为 1 到 16384 的整数，不包含四边留白。"
            showingExportAlert = true; return
        }
        let layout = canvasLayout
        if let error = layout.sizingError {
            exportSucceeded = false; exportAlertTitle = "导出设置有误"
            exportAlertMessage = error
            showingExportAlert = true; return
        }
        finishCanvasDrag()
        if settings.watermarkEdges.contains(where: { settings[$0].usesWatermark }) {
            preferences.library.reload()
            if let error = preferences.library.loadError {
                exportSucceeded = false; exportAlertTitle = "请检查水印文件夹"
                exportAlertMessage = error
                showingExportAlert = true; return
            }
        }
        let snapshot = settings
        let signature = projectSignature
        let safeImages = images.map(\.displayImage)
        let fullSources = images.map { $0.croppedImage == nil ? $0.source : nil }
        let sources = images.map(\.url)
        let projectContext = projectLibrary.captureExport(operation: .longStitch, sourceURLs: sources)
        let localWatermarks = images.flatMap { $0.watermarks.compactMap(\.sourceURL) }
        let inputs = sources + localWatermarks + LongStitchEdge.allCases.compactMap { edge -> URL? in
            guard snapshot[edge].isEnabled, snapshot[edge].usesWatermark,
                  let id = snapshot[edge].watermarkID, let item = preferences.library.item(id: id) else { return nil }
            return preferences.library.imageURL(for: item)
        }
        var watermarks: [LongStitchEdge: NSImage] = [:]
        for edge in LongStitchEdge.allCases where snapshot[edge].isEnabled && snapshot[edge].usesWatermark && snapshot[edge].watermarkID != nil {
            guard let watermark = preferences.watermark(for: edge) else {
                exportSucceeded = false; exportAlertTitle = "水印无法读取"
                exportAlertMessage = "请重新选择\(edge.title)水印，或取消该边水印后再导出。"
                showingExportAlert = true
                return
            }
            watermarks[edge] = watermark
        }
        let watermarkSnapshot = watermarks
        let savePanel = AppFilePanels.save(title: "导出长图",
                                            fileName: snapshot.exportPNG ? "AoiStitcher-长图.png" : "AoiStitcher-长图.jpg")
        savePanel.allowedContentTypes = [snapshot.exportPNG ? .png : .jpeg]
        savePanel.directoryURL = AppPreferences.exportFolder()
        projectBridge.beginExport()
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { projectBridge.endExport(); return }
            do { try ExportFileSafety.validate(destination: url, inputs: inputs) }
            catch {
                exportSucceeded = false
                projectBridge.endExport()
                exportAlertTitle = "请更换保存位置"
                exportAlertMessage = error.localizedDescription
                showingExportAlert = true
                return
            }
            isExporting = true
            publishProjectStatus()
            DispatchQueue.global(qos: .userInitiated).async {
                let result: Result<Void, Error> = Result {
                    try autoreleasepool {
                        let image = try LongStitchRenderer.render(images: safeImages, layout: layout,
                                                                 settings: snapshot, watermarks: watermarkSnapshot, sources: fullSources)
                        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              let data = NSBitmapImageRep(cgImage: cgImage).representation(
                                using: snapshot.exportPNG ? .png : .jpeg,
                                properties: [.compressionFactor: 0.95]) else {
                            throw NSError(domain: "aoipic", code: 3,
                                userInfo: [NSLocalizedDescriptionKey: "无法编码导出图片。"])
                        }
                        try ExportFileSafety.write(data, to: url, protecting: inputs)
                    }
                }
                DispatchQueue.main.async {
                    isExporting = false
                    publishProjectStatus()
                    projectBridge.endExport()
                    switch result {
                    case .success:
                        lastExportDir = url.deletingLastPathComponent().path
                        projectBridge.didExport(operation: .longStitch, signature: signature)
                        if let projectContext { projectLibrary.recordExport(projectContext, outputURL: url) }
                        exportSucceeded = true; exportAlertTitle = "导出成功"
                        exportAlertMessage = "图片已保存：\(url.lastPathComponent)"
                    case .failure(let error):
                        exportSucceeded = false; exportAlertTitle = "导出失败"
                        exportAlertMessage = AppUserFacingError.message(for: error, action: "导出")
                    }
                    showingExportAlert = true
                }
            }
        }
    }

    private func refreshCanvasGeometry() {
        guard let canvasCoordinateView, let viewportCoordinateView,
              canvasCoordinateView.window != nil,
              canvasCoordinateView.window === viewportCoordinateView.window else { return }
        var frames: [UUID: CGRect] = [:]
        let entries = canvasEntries
        let layout = canvasLayout
        if !images.isEmpty { preferences.resolveWatermarkScales(in: layout) }
        for (index, entry) in entries.enumerated() where !entry.isPlaceholder {
            frames[entry.id] = canvasCoordinateView.convert(layout.photoRects[index], to: viewportCoordinateView)
        }
        if photoFrames != frames { photoFrames = frames }
        var nextWatermarkFrames: [LongStitchEdge: CGRect] = [:]
        for edge in LongStitchEdge.allCases {
            if let geometry = watermarkGeometry(for: edge) {
                nextWatermarkFrames[edge] = canvasCoordinateView.convert(geometry.rect, to: viewportCoordinateView)
            }
        }
        if watermarkFrames != nextWatermarkFrames { watermarkFrames = nextWatermarkFrames }
        if draggedItemID != nil, let point = dragDisplay.pointerLocation {
            updateCanvasDrag(atWindowPoint: point)
        }
    }

    private func setupEventMonitor() {
        guard eventMonitor == nil else { return }
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp, .keyDown, .keyUp, .flagsChanged, .magnify]) { event in
            handleCanvasEvent(event)
        }
    }

    private func handleCanvasEvent(_ event: NSEvent) -> NSEvent? {
        let isKeyboardEvent = [.keyDown, .keyUp, .flagsChanged].contains(event.type)
        guard isActive, editingItem == nil,
              let scrollView = hostingScrollView, let window = scrollView.window,
              window.isKeyWindow, window.attachedSheet == nil, !scrollView.isHiddenOrHasHiddenAncestor,
              event.window === window || (isKeyboardEvent && event.window == nil)
        else { return event }
        // Key events do not contain a reliable mouse location. Hit-testing their
        // locationInWindow (often zero) prevented Space from arming canvas panning.
        let pointerLocation = isKeyboardEvent ? window.mouseLocationOutsideOfEventStream : event.locationInWindow
        let pointerInClip = scrollView.contentView.convert(pointerLocation, from: nil)
        let pointerIsInCanvas = scrollView.contentView.bounds.contains(pointerInClip)
        let isTextInput = window.firstResponder is NSTextView || window.firstResponder is NSTextField
        if isKeyboardEvent, isTextInput {
            setPanKeyPressed(false)
            return event
        }
        if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "q",
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !images.isEmpty, window.firstResponder === scrollView.documentView || pointerIsInCanvas {
            guard dragCandidateID == nil, watermarkDrag == nil else { return nil }
            finishRightMousePan()
            setPanKeyPressed(false)
            fitToScreen()
            return nil
        }
        if event.type == .keyDown, event.keyCode == 53, !isTextInput,
           watermarkDrag != nil || selectedWatermarkEdge != nil {
            if watermarkDrag != nil { finishWatermarkDrag(cancelled: true) }
            else { selectedWatermarkEdge = nil }
            return nil
        }
        if event.type == .keyDown, event.keyCode == 53, dragCandidateID != nil {
            finishCanvasDrag()
            return nil
        }
        if event.type == .keyUp, event.keyCode == settings.panKey.keyCode, isPanKeyPressed {
            setPanKeyPressed(false)
            return nil
        }
        if event.type == .flagsChanged, settings.panKey.keyCode == nil {
            let pressed = event.modifierFlags.contains(settings.panKey.modifierFlags)
            if !settings.keyboardPanEnabled { setPanKeyPressed(false); return event }
            if !pressed || (pointerIsInCanvas && watermarkDrag == nil && dragCandidateID == nil && rightPress == nil) {
                setPanKeyPressed(pressed)
            }
            return event
        }
        if event.type == .keyDown, settings.keyboardPanEnabled, !isTextInput, !event.modifierFlags.contains(.command),
           event.keyCode == settings.panKey.keyCode, pointerIsInCanvas || isPanKeyPressed {
            // Consume repeats as well: passing repeated Space to AppKit causes the alert sound.
            if watermarkDrag == nil && dragCandidateID == nil && rightPress == nil { setPanKeyPressed(true) }
            return nil
        }
        // Releasing the key stops panning immediately, but the mouse sequence
        // still belongs to us until mouse-up because its mouse-down was consumed.
        if isPanMouseSequenceActive {
            if event.type == .leftMouseDragged, isPanKeyPressed,
               let panStartPoint, let panStartOrigin {
                LongStitchViewportNavigation.drag(from: panStartPoint, to: event.locationInWindow,
                                                  origin: panStartOrigin, in: scrollView)
                return nil
            }
            if event.type == .leftMouseDragged { return nil }
            if event.type == .leftMouseUp {
                isPanMouseSequenceActive = false
                panStartPoint = nil
                panStartOrigin = nil
                if isPanKeyPressed { NSCursor.openHand.set() }
                return nil
            }
            if event.type == .leftMouseDown {
                isPanMouseSequenceActive = false
                panStartPoint = nil
                panStartOrigin = nil
            }
        }
        if [.leftMouseDown, .rightMouseDown, .scrollWheel, .magnify].contains(event.type), !pointerIsInCanvas {
            if event.type == .leftMouseDown || event.type == .rightMouseDown { setPanKeyPressed(false) }
            return event
        }

        if event.type == .rightMouseDown, !images.isEmpty,
           let press = LongStitchRightPress(at: event.locationInWindow, origin: scrollView.contentView.bounds.origin,
                                            input: settings.interaction) {
            guard dragCandidateID == nil, watermarkDrag == nil, !isPanMouseSequenceActive else { return nil }
            setPanKeyPressed(false)
            window.makeFirstResponder(scrollView.documentView)
            rightPress = press
            return nil
        }
        if let press = rightPress {
            switch event.type {
            case .scrollWheel:
                if let factor = rightPress?.zoom(EditorScroll(event), input: settings.interaction) {
                    if press.dragging { NSCursor.arrow.set() }
                    LongStitchViewportNavigation.zoom(factor, in: scrollView, atWindowPoint: event.locationInWindow)
                }
                return nil
            case .rightMouseDragged:
                guard rightPress?.pan(to: event.locationInWindow, input: settings.interaction) == true else { return nil }
                if !press.dragging { NSCursor.closedHand.set() }
                LongStitchViewportNavigation.drag(from: press.start, to: event.locationInWindow,
                                                  origin: press.origin, in: scrollView)
                return nil
            case .rightMouseUp:
                finishRightMousePan()
                return nil
            case .leftMouseDown, .magnify:
                return nil
            default: break
            }
        }

        if event.type == .magnify || event.type == .scrollWheel {
            guard !images.isEmpty, watermarkDrag == nil, dragCandidateID == nil,
                  !isPanMouseSequenceActive else { return nil }
            if event.type == .magnify {
                LongStitchViewportNavigation.zoom(EditorScroll.pinchZoom(event),
                                                  in: scrollView, atWindowPoint: event.locationInWindow)
            } else {
                let scroll = EditorScroll(event)
                if let factor = scroll.canvasZoom(settings.interaction) {
                    LongStitchViewportNavigation.zoom(factor, in: scrollView, atWindowPoint: event.locationInWindow)
                } else {
                    LongStitchViewportNavigation.pan(by: scroll.stitchPanDelta(for: settings.direction), in: scrollView)
                }
            }
            return nil
        }

        if watermarkDrag != nil {
            if event.type == .leftMouseDragged {
                updateWatermarkDrag(atWindowPoint: event.locationInWindow)
                return nil
            }
            if event.type == .leftMouseUp {
                updateWatermarkDrag(atWindowPoint: event.locationInWindow)
                finishWatermarkDrag()
                return nil
            }
        }

        // The canvas monitor runs before SwiftUI dispatches the click. Use the toolbar's
        // live window coordinates even when it sits over a different photo after zooming.
        if event.type == .leftMouseDown, selectedImageID != nil, draggedItemID == nil,
           let toolbarCoordinateView, toolbarCoordinateView.window === window,
           toolbarCoordinateView.bounds.contains(toolbarCoordinateView.convert(event.locationInWindow, from: nil)) {
            return event
        }

        if event.type == .leftMouseDown, settings.keyboardPanEnabled, settings.panKey.keyCode == nil {
            setPanKeyPressed(event.modifierFlags.contains(settings.panKey.modifierFlags))
        }
        if event.type == .leftMouseDown, isPanKeyPressed, !images.isEmpty {
            let clipView = scrollView.contentView
            window.makeFirstResponder(scrollView.documentView)
            isPanMouseSequenceActive = true
            panStartPoint = event.locationInWindow
            panStartOrigin = clipView.bounds.origin
            NSCursor.closedHand.set()
            return nil
        }

        if event.type == .leftMouseDown {
            guard let canvasCoordinateView, let viewportCoordinateView,
                  canvasCoordinateView.window === window else { return event }
            let viewportPoint = viewportCoordinateView.convert(event.locationInWindow, from: nil)
            finishCanvasDrag()
            window.makeFirstResponder(scrollView.documentView)
            let click = canvasCoordinateView.convert(event.locationInWindow, from: nil)
            let layout = canvasLayout
            if let edge = selectedWatermarkEdge, let geometry = watermarkGeometry(for: edge) {
                let frame = canvasCoordinateView.convert(geometry.rect, to: viewportCoordinateView)
                if let corner = LongStitchWatermarkGeometry.handle(at: viewportPoint, in: frame) {
                    beginWatermarkDrag(edge: edge, corner: corner, event: event)
                    return nil
                }
            }
            for edge in LongStitchEdge.allCases.reversed() {
                if let geometry = watermarkGeometry(for: edge), geometry.rect.contains(click) {
                    beginWatermarkDrag(edge: edge, corner: nil, event: event)
                    return nil
                }
            }
            selectedWatermarkEdge = nil
            for (index, item) in images.enumerated() {
                let rect = layout.photoRects[index]
                if rect.contains(click) {
                    let viewportRect = canvasCoordinateView.convert(rect, to: viewportCoordinateView)
                    selectedImageID = item.id
                    dragCandidateID = item.id
                    dragStartLocation = event.locationInWindow
                    dragClickOffsetInCanvas = axisCoordinate(click) - axisCoordinate(CGPoint(x: rect.midX, y: rect.midY))
                    dragPointerOffset = CGSize(width: viewportPoint.x - viewportRect.midX,
                                               height: viewportPoint.y - viewportRect.midY)
                    dragPreviewSize = viewportRect.size
                    dragDisplay.center = CGPoint(x: viewportRect.midX, y: viewportRect.midY)
                    let origin = settings.direction.isVertical ? layout.contentRect.minY : layout.contentRect.minX
                    var centers = [origin + axisLength(rect.size) / 2]
                    for (otherIndex, other) in images.enumerated() where other.id != item.id {
                        centers.append(centers.last! + axisLength(layout.photoRects[otherIndex].size) + CGFloat(settings.spacing))
                    }
                    dragDisplay.insertionCenters = centers
                    return nil
                }
            }
            selectedImageID = nil
        }

        if event.type == .leftMouseDragged, let candidateID = dragCandidateID {
            if draggedItemID == nil, let start = dragStartLocation {
                let distance = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
                guard distance >= 6,
                      let index = images.firstIndex(where: { $0.id == candidateID }) else { return nil }
                dragInsertionIndex = index
                draggedItemID = candidateID
                startDragAutoScroll()
            }
            updateCanvasDrag(atWindowPoint: event.locationInWindow)
            return nil
        }

        if event.type == .leftMouseUp, dragCandidateID != nil {
            if draggedItemID != nil { updateCanvasDrag(atWindowPoint: event.locationInWindow) }
            finishCanvasDrag(commit: true)
            return nil
        }
        return event
    }

    private func updateCanvasDrag(atWindowPoint point: NSPoint) {
        guard let canvasCoordinateView, let viewportCoordinateView,
              draggedItemID != nil,
              let currentIndex = dragInsertionIndex else { return }
        dragDisplay.pointerLocation = point
        let viewportPoint = viewportCoordinateView.convert(point, from: nil)
        let center = CGPoint(x: viewportPoint.x - dragPointerOffset.width,
                             y: viewportPoint.y - dragPointerOffset.height)
        if dragDisplay.center != center { dragDisplay.center = center }

        // Use fixed insertion-slot centers, independent of placeholder animation.
        let centers = dragDisplay.insertionCenters
        guard centers.indices.contains(currentIndex) else { return }
        let visualCenter = axisCoordinate(canvasCoordinateView.convert(point, from: nil)) - dragClickOffsetInCanvas
        var index = currentIndex
        let hysteresis = 8 / max(0.001, hostingScrollView?.magnification ?? 1)
        while index > 0 {
            let distance = centers[index] - centers[index - 1]
            let threshold = (centers[index - 1] + centers[index]) / 2 - min(hysteresis, distance * 0.2)
            guard visualCenter < threshold else { break }
            index -= 1
        }
        while index + 1 < centers.count {
            let distance = centers[index + 1] - centers[index]
            let threshold = (centers[index] + centers[index + 1]) / 2 + min(hysteresis, distance * 0.2)
            guard visualCenter > threshold else { break }
            index += 1
        }
        if index != currentIndex {
            dragInsertionIndex = index
        }
    }

    private func startDragAutoScroll() {
        guard dragAutoScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            guard self.draggedItemID != nil,
                  let point = self.dragDisplay.pointerLocation,
                  let viewportCoordinateView = self.viewportCoordinateView,
                  let scrollView = self.hostingScrollView,
                  scrollView.documentView != nil else { return }
            let clipView = scrollView.contentView
            let localPoint = viewportCoordinateView.convert(point, from: nil)
            let viewport = clipView.convert(clipView.bounds, to: viewportCoordinateView)
            let vertical = self.settings.direction.isVertical
            let cross = vertical ? localPoint.x : localPoint.y
            guard cross >= (vertical ? viewport.minX : viewport.minY),
                  cross <= (vertical ? viewport.maxX : viewport.maxY) else { return }
            let position = vertical ? localPoint.y : localPoint.x
            let leadingDistance = position - (vertical ? viewport.minY : viewport.minX)
            let trailingDistance = (vertical ? viewport.maxY : viewport.maxX) - position
            let edgeSize: CGFloat = 64
            let distance: CGFloat
            let direction: CGFloat
            if leadingDistance < edgeSize {
                distance = leadingDistance; direction = -1
            } else if trailingDistance < edgeSize {
                distance = trailingDistance; direction = 1
            } else { return }

            let intensity = pow(max(0, min(1, (edgeSize - distance) / edgeSize)), 2)
            let step = direction * (1 + 17 * intensity)
            let start = clipView.convert(localPoint, from: viewportCoordinateView)
            let target = NSPoint(x: localPoint.x + (vertical ? 0 : step),
                                 y: localPoint.y + (vertical ? step : 0))
            let end = clipView.convert(target, from: viewportCoordinateView)
            var bounds = clipView.bounds
            bounds.origin.x += end.x - start.x
            bounds.origin.y += end.y - start.y
            let constrained = clipView.constrainBoundsRect(bounds)
            guard abs(constrained.minY - clipView.bounds.minY) > 0.01 ||
                  abs(constrained.minX - clipView.bounds.minX) > 0.01 else { return }
            clipView.scroll(to: constrained.origin)
            scrollView.reflectScrolledClipView(clipView)
            self.updateCanvasDrag(atWindowPoint: point)
        }
        RunLoop.main.add(timer, forMode: .common)
        dragAutoScrollTimer = timer
    }

    private func stopDragAutoScroll() {
        dragAutoScrollTimer?.invalidate()
        dragAutoScrollTimer = nil
    }

    private func setPanKeyPressed(_ pressed: Bool) {
        guard settings.keyboardPanEnabled || !pressed else { return }
        if !pressed {
            panStartPoint = nil
            panStartOrigin = nil
        }
        guard pressed != isPanKeyPressed else { return }
        if pressed {
            finishCanvasDrag()
            finishWatermarkDrag()
            NSCursor.openHand.push()
        } else {
            NSCursor.pop()
        }
        isPanKeyPressed = pressed
    }

    private func finishRightMousePan() {
        if rightPress?.dragging == true { NSCursor.arrow.set() }
        rightPress = nil
    }

    private func removeEventMonitor() {
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
        eventMonitor = nil
        finishCanvasDrag()
        finishWatermarkDrag()
        finishRightMousePan()
        setPanKeyPressed(false)
        isPanMouseSequenceActive = false
    }

    private var projectSignature: String { signature(for: settings) }

    private func signature(for layout: LongStitchSettings) -> String {
        let marks = layout.watermarkEdges.compactMap { edge -> String? in
            guard layout[edge].usesWatermark, let item = preferences.library.item(id: layout[edge].watermarkID) else { return nil }
            return (item.fileID ?? "") + ":" + (item.revision ?? "")
        }
        return ProjectCompositionSignature.longStitch(images, settings: layout) + marks.joined(separator: "|")
    }

    private func publishProjectStatus(settings suppliedSettings: LongStitchSettings? = nil) {
        projectBridge.update(operation: .longStitch, count: images.count,
            signature: signature(for: suppliedSettings ?? settings),
            isBusy: projectImportInProgress || localImportCount > 0 || isExporting)
    }

    private func receiveFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canImportDroppedImages, acceptsFileDrops else { return false }
        let generation = UUID()
        fileDropGeneration = generation
        return EditorFileDropContent.loadFileURLs(from: providers) { urls in
            guard acceptsFileDrops, fileDropGeneration == generation,
                  !urls.isEmpty else { return }
            // The batch importer decodes first, then appends in source order.
            projectBridge.send(operation: .longStitch, urls: urls)
        }
    }

    private func receiveProjectImages() {
        guard !projectImportInProgress, localImportCount == 0, !isExporting,
              let request = projectBridge.request, request.operation == .longStitch else { return }
        projectImportInProgress = true
        publishProjectStatus()
        projectBridge.consume(id: request.id)
        let urls = request.urls
        Task {
            let batch = await Task.detached(priority: .userInitiated) { LongStitchImageBatch(urls) }.value
            defer {
                projectImportInProgress = false
                publishProjectStatus()
            }
            if let failure = batch.failureMessage { showImportError(failure); return }
            if request.mode == .replace { clearCanvas() }
            withAnimation { images.append(contentsOf: batch.items()) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fitToScreen() }
        }
    }
}

struct LongStitchNavigationHint: View {
    let input: CanvasInteractionSettings

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text("\(input.stitchWheelHint) · \(input.gestureHint) · \(input.panHint)").fixedSize()
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(input.stitchWheelHint) · \(input.gestureHint)")
                Text(input.panHint)
            }.fixedSize()
            VStack(alignment: .trailing, spacing: 1) {
                Text(input.stitchWheelHint)
                Text("\(input.gestureHint) · \(input.panHint)")
            }
            .lineLimit(1).minimumScaleFactor(0.80)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(input.stitchInstructions)
        .accessibilityIdentifier("long-stitch-navigation-hint")
        .help([input.stitchInstructions, input.zoomDetails(in: .longStitch),
               "左键拖动照片调整顺序。", "设置 → 操作与快捷键 → 长图拼接"]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

private struct LongStitchCanvasEntry: Identifiable {
    let item: StitchItem
    let isPlaceholder: Bool
    var id: UUID { item.id }
}

private struct LongStitchViewportReader: NSViewRepresentable {
    @Binding var view: NSView?

    func makeNSView(context: Context) -> NSView {
        let coordinateView = LongStitchCoordinateNSView()
        DispatchQueue.main.async { view = coordinateView }
        return coordinateView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if view !== nsView { DispatchQueue.main.async { view = nsView } }
    }
}

private final class LongStitchCoordinateNSView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct LongStitchWatermarkDrag {
    let edge: LongStitchEdge
    let corner: LongStitchWatermarkCorner?
    let originalMargin: LongStitchMargin
    let startRect: CGRect
    let region: CGRect
    let imageSize: CGSize
    let startPoint: CGPoint
    var hasMoved = false
}
