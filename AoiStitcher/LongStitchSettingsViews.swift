import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct LongStitchSidebarPage<Content: View>: View {
    let title: String
    var onBack: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").frame(width: 20, height: 22)
                }
                .buttonStyle(.borderless).help("返回").accessibilityLabel("返回")
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 42)
            Divider()
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background { LongStitchStableScrollViewConfigurator() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.background)
    }
}

struct LongStitchEdgeEditor: View {
    @ObservedObject var preferences: LongStitchPreferences
    let edge: LongStitchEdge
    var canvasLayout: LongStitchLayout?
    var onWillChange: (() -> Void)?
    var onBack: () -> Void
    var onSelectEdge: (LongStitchEdge) -> Void
    var onLocateWatermark: ((LongStitchEdge) -> Void)?
    var openLibrary: (LongStitchEdge) -> Void
    @State private var copyTargets: Set<LongStitchEdge> = []
    @State private var watermarkImageSize: CGSize?

    private var margin: LongStitchMargin { preferences.settings[edge].sanitized() }
    private var item: WatermarkLibraryItem? { preferences.library.item(id: margin.watermarkID) }
    private var region: CGRect? { canvasLayout?.marginRects[edge] }
    private var effectiveScale: Double {
        guard let canvasLayout, let region, let watermarkImageSize else { return margin.watermarkScale }
        return LongStitchLayout.effectiveWatermarkScale(
            imageSize: watermarkImageSize, in: region,
            contentShortEdge: min(canvasLayout.contentRect.width, canvasLayout.contentRect.height), margin: margin
        )
    }
    private var maximumWatermarkSize: CGSize? {
        guard let region, let watermarkImageSize, region.width > 0, region.height > 0 else { return nil }
        return LongStitchLayout.maximumWatermarkSize(imageSize: watermarkImageSize, in: region)
    }
    private var watermarkRect: CGRect? {
        guard let canvasLayout, let region, let watermarkImageSize else { return nil }
        return LongStitchLayout.watermarkRect(
            imageSize: watermarkImageSize, in: region,
            contentShortEdge: min(canvasLayout.contentRect.width, canvasLayout.contentRect.height), margin: margin
        )
    }
    private var canMoveHorizontally: Bool {
        guard margin.size > 0 else { return false }
        guard let region, let watermarkRect else { return true }
        return region.width - watermarkRect.width > 0.01
    }
    private var canMoveVertically: Bool {
        guard margin.size > 0 else { return false }
        guard let region, let watermarkRect else { return true }
        return region.height - watermarkRect.height > 0.01
    }
    private var scalePercentageBinding: Binding<Double> {
        let scale = binding(\.watermarkScale)
        return Binding(get: { effectiveScale * 100 }, set: { scale.wrappedValue = $0 / 100 })
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<LongStitchMargin, Value>) -> Binding<Value> {
        let target = edge
        return Binding {
            preferences.settings[target][keyPath: keyPath]
        } set: { value in
            onWillChange?()
            var next = preferences.settings
            var margin = next[target]
            margin[keyPath: keyPath] = value
            next[target] = margin.sanitized()
            preferences.settings = next
        }
    }

    private func percentageBinding(_ keyPath: WritableKeyPath<LongStitchMargin, Double>) -> Binding<Double> {
        let original = binding(keyPath)
        return Binding(get: { original.wrappedValue * 100 }, set: { original.wrappedValue = $0 / 100 })
    }

    var body: some View {
        LongStitchSidebarPage(title: "留白与水印", onBack: onBack) {
            VStack(alignment: .leading, spacing: 16) {
                AppSegmentedPicker("调整方向", selection: Binding(get: { edge }, set: { value in
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    onSelectEdge(value)
                }), options: LongStitchEdge.allCases.map { AppSegment($0.title, value: $0) })

                HStack(spacing: 6) {
                    Text("\(edge.title)留白").frame(width: 56, alignment: .leading)
                    Toggle("\(edge.title)留白", isOn: binding(\.isEnabled))
                        .toggleStyle(.appSwitch).controlSize(.small).fixedSize()
                    Spacer(minLength: 4)
                    LongStitchNumberField(title: "留白大小", value: binding(\.size), range: 0...16_384)
                        .disabled(!margin.isEnabled)
                    Text("px").foregroundStyle(.secondary)
                }
                AppSlider(value: Binding(get: { min(margin.size, 1600) }, set: { binding(\.size).wrappedValue = $0.rounded() }),
                       in: 0...1600) { editing in
                    if editing { LongStitchNumericEditing.discardDrafts() }
                }
                    .disabled(!margin.isEnabled)
                    .accessibilityLabel("留白大小")
                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        LongStitchLibraryThumbnail(library: preferences.library, itemID: item?.id)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item?.name ?? "未选择水印")
                                .font(.callout.weight(.medium)).lineLimit(2)
                            if let item, !item.note.isEmpty {
                                Text(item.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    HStack {
                        Button(item == nil ? "选择水印" : "更换水印") { openLibrary(edge) }
                        Spacer()
                        Button("移除水印") {
                            onWillChange?()
                            preferences.selectWatermark(nil, for: edge)
                        }.buttonStyle(.borderless).disabled(item == nil)
                    }
                    Button {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        onLocateWatermark?(edge)
                    } label: {
                        Label("在画布中定位", systemImage: "scope")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(onLocateWatermark == nil || item == nil || margin.size <= 0)
                }
                .disabled(!margin.isEnabled)

                if margin.isEnabled && item != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("水印大小")
                            Spacer()
                            LongStitchNumberField(title: "水印大小百分比", value: scalePercentageBinding,
                                                  range: 5...100, decimals: 1)
                            Text("%").foregroundStyle(.secondary)
                        }
                        AppSlider(value: scalePercentageBinding, in: 5...100) { editing in
                            if editing { LongStitchNumericEditing.discardDrafts() }
                        }
                            .accessibilityLabel("水印大小百分比")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("100% 为保持原比例、完整放入当前留白的最大尺寸。")
                            if let maximumWatermarkSize {
                                Text("最大尺寸：\(Int(maximumWatermarkSize.width.rounded())) × \(Int(maximumWatermarkSize.height.rounded())) px")
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(alignment: .top, spacing: 14) {
                            positionGrid
                            VStack(alignment: .leading, spacing: 6) {
                                Text("对齐位置").font(.callout)
                                Text("选择九宫格后，可用下方数值微调。")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        percentageRow("水平偏移", keyPath: \.offsetX, isAvailable: canMoveHorizontally,
                                      unavailableReason: margin.size <= 0
                                        ? "请先增加留白大小，再调整水印位置。"
                                        : "水印已占满留白宽度，缩小水印后可左右移动。")
                        percentageRow("垂直偏移", keyPath: \.offsetY, isAvailable: canMoveVertically,
                                      unavailableReason: margin.size <= 0
                                        ? "请先增加留白大小，再调整水印位置。"
                                        : "水印已占满留白高度，缩小水印后可上下移动。")
                        Text("−100% 为左侧或顶部，0% 居中，100% 为右侧或底部。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("恢复水印大小和位置") {
                            LongStitchNumericEditing.discardDrafts()
                            onWillChange?()
                            preferences.resetWatermarkPlacement(for: edge)
                        }.buttonStyle(.borderless)
                    }
                    Divider()
                    copyControls
                }
            }.id(edge)
        }
        .onChange(of: edge) { _, _ in copyTargets.removeAll() }
        .task(id: "\(item?.id.uuidString ?? "")-\(preferences.library.generation)") { watermarkImageSize = preferences.library.image(for: item?.id)?.size }
    }

    private var positionGrid: some View {
        VStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { column in
                        let x = Double(column - 1)
                        let y = Double(row - 1)
                        let selected = (canMoveHorizontally ? abs(margin.offsetX - x) < 0.005 : column == 1)
                            && (canMoveVertically ? abs(margin.offsetY - y) < 0.005 : row == 1)
                        Button {
                            LongStitchNumericEditing.discardDrafts()
                            onWillChange?()
                            var next = preferences.settings
                            if canMoveHorizontally { next[edge].offsetX = x }
                            if canMoveVertically { next[edge].offsetY = y }
                            preferences.settings = next
                        } label: {
                            Circle().fill(selected ? AppPalette.accent : Color.secondary.opacity(0.55))
                                .frame(width: 5, height: 5)
                                .frame(width: 23, height: 23)
                                .background(selected ? AppPalette.accent.opacity(0.15) : AppPalette.surface,
                                            in: RoundedRectangle(cornerRadius: 4))
                                .overlay { RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25)) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(["左", "中", "右"][column])\(["上", "中", "下"][row])对齐")
                    }
                }
            }
        }
        .disabled(!canMoveHorizontally && !canMoveVertically)
    }

    private func percentageRow(_ title: String, keyPath: WritableKeyPath<LongStitchMargin, Double>,
                               isAvailable: Bool, unavailableReason: String) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                LongStitchNumberField(title: title, value: percentageBinding(keyPath), range: -100...100, decimals: 1)
                    .disabled(!isAvailable)
                Text("%").foregroundStyle(.secondary)
            }
            AppSlider(value: percentageBinding(keyPath), in: -100...100) { editing in
                if editing { LongStitchNumericEditing.discardDrafts() }
            }
                .accessibilityLabel(title)
                .disabled(!isAvailable)
            if !isAvailable {
                Text(unavailableReason)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var copyControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("复用到其他留白").font(.callout.weight(.semibold))
            HStack(spacing: 10) {
                ForEach(LongStitchEdge.allCases.filter { $0 != edge }) { target in
                    Toggle(target.title, isOn: Binding(
                        get: { copyTargets.contains(target) },
                        set: { selected in
                            if selected { copyTargets.insert(target) } else { copyTargets.remove(target) }
                        }
                    )).toggleStyle(.checkbox)
                }
            }
            Text("仅更换所选边的水印，保留各自的大小和位置。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("应用到所选留白") {
                onWillChange?()
                preferences.copyWatermark(from: edge, to: Array(copyTargets))
                copyTargets.removeAll()
            }.disabled(copyTargets.isEmpty || item == nil)
        }
        .disabled(!margin.isEnabled)
    }
}

enum WatermarkFilePicker {
    static func choose(multiple: Bool) -> [URL] {
        let panel = AppFilePanels.open(title: multiple ? "导入水印素材" : "导入并使用水印", prompt: "导入")
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = multiple
        return panel.runModal() == .OK ? panel.urls : []
    }
}

struct LongStitchWatermarkLibraryPage: View {
    @ObservedObject var preferences: LongStitchPreferences
    let target: LongStitchEdge?
    var forPhoto = false
    var onBack: () -> Void
    var onSelected: (UUID) -> Void
    @State private var search = ""
    @State private var subfolder = ""
    @State private var editingID: UUID?
    @State private var pendingDelete: WatermarkLibraryItem?
    @State private var errorMessage: String?
    @State private var importing = false
    @AppStorage("watermarkLibrary.previewBackground") private var background = 3

    private var library: WatermarkLibraryStore { preferences.library }
    private var title: String {
        if forPhoto { return "选择照片水印" }
        return target.map { "选择\($0.title)水印" } ?? "水印素材库"
    }
    private var filteredItems: [WatermarkLibraryItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.items.reversed().filter { item in
            (subfolder.isEmpty || item.folder == subfolder || item.folder.hasPrefix(subfolder + "/")) &&
            (query.isEmpty || item.name.localizedCaseInsensitiveContains(query) || item.note.localizedCaseInsensitiveContains(query))
        }
    }

    private var folderToolbar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("全部水印") { subfolder = "" }
                if !library.folders.isEmpty {
                    Divider()
                    ForEach(library.folders, id: \.self) { path in
                        Button(path) { subfolder = path }
                    }
                }
            } label: {
                Label(subfolder.isEmpty ? "全部水印" : subfolder, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
            }.menuStyle(.borderlessButton).frame(maxWidth: .infinity, alignment: .leading)
            Button {
                do {
                    let url = try WatermarkFolder.folder(subfolder, in: library.directory)
                    if !NSWorkspace.shared.open(url) { errorMessage = "无法打开水印文件夹。" }
                } catch { errorMessage = error.localizedDescription }
            } label: {
                Image(systemName: "folder.badge.gearshape").frame(width: 22, height: 20)
            }.buttonStyle(.borderless).help("在访达中打开水印文件夹").accessibilityLabel("打开水印文件夹")
            Button { library.reload() } label: {
                Image(systemName: "arrow.clockwise").frame(width: 22, height: 20)
            }.buttonStyle(.borderless).help("立即刷新").accessibilityLabel("刷新水印库")
        }
    }


    var body: some View {
        Group {
            if let editingID {
                LongStitchWatermarkMetadataPage(preferences: preferences, itemID: editingID,
                                                onBack: { self.editingID = nil })
            } else {
                LongStitchSidebarPage(title: title, onBack: onBack) {
                    VStack(alignment: .leading, spacing: 12) {
                        folderToolbar
                        HStack(spacing: 8) {
                            TextField("搜索名称或备注", text: $search)
                                .textFieldStyle(.appRoundedBorder)
                                .accessibilityLabel("搜索水印名称或备注")
                            Button(action: importFiles) {
                                Label("导入", systemImage: "plus").fixedSize()
                            }.buttonStyle(.appPrimary).controlSize(.small)
                                .help("可同时导入多张图片。只选一张时会直接应用到当前目标。")
                        }
                        if let error = library.loadError {
                            Text(error).font(.caption).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if library.items.isEmpty {
                            VStack(spacing: 9) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 26)).foregroundStyle(AppPalette.secondaryText)
                                Text("还没有水印").font(.callout.weight(.medium))
                                Text("可一次导入多张图片，在照片和长图中重复使用。")
                                    .multilineTextAlignment(.center).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity).padding(.vertical, 30)
                        } else if filteredItems.isEmpty {
                            Text("没有匹配的水印").foregroundStyle(.secondary)
                            Button("查看全部水印") { subfolder = ""; search = "" }.buttonStyle(.borderless)
                        } else {
                            AppSegmentedPicker("预览底色", selection: $background, options: [
                                AppSegment("自动", value: 3), AppSegment("透明", value: 0),
                                AppSegment("浅色", value: 1), AppSegment("深色", value: 2)
                            ]).controlSize(.small)
                            HStack {
                                Text(forPhoto ? "点选图片添加到照片" :
                                    target.map { "点选图片应用到\($0.title)留白" } ?? "点选图片查看与编辑")
                                Spacer()
                                Text("\(filteredItems.count) 个")
                            }.font(.caption).foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.flexible(minimum: 72), spacing: 10),
                                                GridItem(.flexible(minimum: 72))], spacing: 12) {
                                ForEach(filteredItems) { item in
                                    libraryTile(item)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { library.refreshFromDisk() }
        .onChange(of: library.directory) { _, _ in subfolder = ""; editingID = nil; search = "" }
        .onChange(of: library.folders) { _, paths in
            if !paths.contains(subfolder) { subfolder = "" }
        }
        .onChange(of: library.items) { _, rows in
            if let editingID, !rows.contains(where: { $0.id == editingID }) { self.editingID = nil }
        }
        .disabled(importing)
        .overlay { if importing {
            ProgressView("正在导入水印…").padding().background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 10))
        } }
        .alert("将水印文件移到废纸篓？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { item in
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("移到废纸篓", role: .destructive) {
                do { try preferences.deleteWatermark(item.id) }
                catch { errorMessage = error.localizedDescription }
            }
        } message: { item in
            let users = LongStitchEdge.allCases.filter { preferences.settings[$0].watermarkID == item.id }.map(\.title)
            let affected = users.isEmpty ? "" : "\n长图的\(users.joined(separator: "、"))留白也会取消使用此水印。"
            Text("水印库中的文件将移到废纸篓。\n\(library.imageURL(for: item).path)\(affected)")
        }
        .alert("水印素材库提示", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("确定") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private func libraryTile(_ item: WatermarkLibraryItem) -> some View {
        let selected = target.map { preferences.settings[$0].watermarkID == item.id } ?? false
        return VStack(spacing: 5) {
            Button {
                if target == nil && !forPhoto {
                    editingID = item.id
                } else if library.image(for: item.id) != nil {
                    onSelected(item.id)
                } else {
                    errorMessage = "无法读取“\(item.name)”，请重新导入图片。"
                }
            } label: {
                LongStitchLibraryThumbnail(library: library, itemID: item.id, background: background)
                    .frame(maxWidth: .infinity).frame(height: 78)
                    .overlay {
                        if selected { RoundedRectangle(cornerRadius: 5).strokeBorder(AppPalette.accent, lineWidth: 2) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, AppPalette.accent).font(.system(size: 16)).padding(5)
                        }
                    }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(item.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            HStack(spacing: 3) {
                Text(item.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Menu {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([library.imageURL(for: item)])
                    }
                    Button("名称与备注…") { editingID = item.id }
                    if !forPhoto {
                        Divider()
                        Button("移到废纸篓…", role: .destructive) { pendingDelete = item }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 18).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("管理\(item.name)")
            }
        }
        .help(item.note.isEmpty ? item.name : "\(item.name)\n\(item.note)")
    }

    private func importFiles() {
        let urls = WatermarkFilePicker.choose(multiple: true)
        guard !urls.isEmpty else { return }
        let destination = library.directory
        let folder = subfolder
        importing = true
        search = ""
        Task { @MainActor in
            defer { importing = false }
            var failures: [String] = []
            for url in urls {
                await Task.yield()
                do {
                    let imported = try autoreleasepool {
                        guard destination == library.directory else { throw WatermarkLibraryError.busy }
                        return try library.importImage(from: url, name: "", note: "", into: folder)
                    }
                    if urls.count == 1 && (target != nil || forPhoto) { onSelected(imported.id) }
                } catch {
                    failures.append("\(url.lastPathComponent) • \(error.localizedDescription)")
                }
            }
            if !failures.isEmpty {
                errorMessage = "\(failures.count) 张未能导入\n" + failures.prefix(3).joined(separator: "\n")
            }
        }
    }
}

struct LongStitchWatermarkMetadataPage: View {
    @ObservedObject var preferences: LongStitchPreferences
    let itemID: UUID
    var onBack: () -> Void
    @State private var name = ""
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var preview: NSImage?

    var body: some View {
        LongStitchSidebarPage(title: "名称与备注", onBack: onBack) {
            VStack(alignment: .leading, spacing: 14) {
                LongStitchWatermarkPreview(image: preview)
                VStack(alignment: .leading, spacing: 6) {
                    Text("名称").font(.callout)
                    TextField("水印名称", text: $name).textFieldStyle(.appRoundedBorder)
                    Text("修改名称会同步更改访达中的文件名。").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("备注").font(.callout)
                    TextField("可选，方便查找和区分", text: $note, axis: .vertical)
                        .textFieldStyle(.appRoundedBorder).lineLimit(3...5)
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("保存修改") {
                    do {
                        try preferences.library.update(id: itemID, name: name, note: note)
                        onBack()
                    } catch { errorMessage = error.localizedDescription }
                }
                .buttonStyle(.appPrimary)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear {
            guard let item = preferences.library.item(id: itemID) else { return }
            name = item.name; note = item.note
        }
        .task(id: preferences.library.generation) { preview = preferences.library.thumbnail(for: itemID, maximumDimension: 600) }
    }
}

struct LongStitchLibraryThumbnail: View {
    @ObservedObject var library: WatermarkLibraryStore
    let itemID: UUID?
    var background: Int = 3
    @State private var thumbnail: NSImage?
    @State private var useDarkBackground = false

    // Sample the thumbnail once. Ignore transparent pixels and compare premultiplied
    // brightness with total alpha so fine white signatures get a dark preview.
    private func prefersDarkBackground(_ image: NSImage?) -> Bool {
        guard let pixels = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let sample = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                     bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = sample.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        sample.interpolationQuality = .high
        sample.draw(pixels, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        var brightness = 0, alpha = 0
        for index in stride(from: 0, to: 2048, by: 2) {
            brightness += Int(bytes[index])
            alpha += Int(bytes[index + 1])
        }
        return brightness * 2 > alpha
    }


    var body: some View {
        ZStack {
            if background == 3 { Color(white: useDarkBackground ? 0.20 : 1) }
            else if background == 1 { Color.white }
            else if background == 2 { Color(white: 0.15) }
            else { TransparencyCheckerboard() }
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit().padding(4)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25)) }
        .task(id: "\(itemID?.uuidString ?? "")-\(library.generation)") {
            thumbnail = library.thumbnail(for: itemID, maximumDimension: 300)
            useDarkBackground = prefersDarkBackground(thumbnail)
        }
    }
}

private struct LongStitchWatermarkPreview: View {
    let image: NSImage?
    @State private var background = 0

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if background == 0 { TransparencyCheckerboard() }
                else if background == 1 { Color.white }
                else { Color(white: 0.15) }
                if let image { Image(nsImage: image).resizable().scaledToFit().padding(12) }
                else { Label("尚未选择图片", systemImage: "photo").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity).frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.25)) }
            AppSegmentedPicker("预览底色", selection: $background, options: [
                AppSegment("透明", value: 0), AppSegment("浅色", value: 1), AppSegment("深色", value: 2)
            ])
        }
    }
}
