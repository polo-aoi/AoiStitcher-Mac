import AppKit
import Combine
import ImageIO
import SwiftUI

/// A branch opens a new level. A leaf stays among its siblings.
struct PaperFolderLevel {
    let path: [PaperLibraryFolder]
    let tabs: [PaperLibraryFolder]
    let leafID: UUID?
    var title: PaperLibraryFolder? { path.last }
    var parentID: UUID? { path.dropLast().last?.id }
    var fullPath: String { (["纸张库"] + path.map(\.name)).joined(separator: " / ") }

    init(selection: UUID?, folders: [PaperLibraryFolder]) {
        var trail = Self.path(to: selection, in: folders)
        let leaf = trail.last.flatMap { folder in
            folders.contains { $0.parentID == folder.id } ? nil : folder.id
        }
        if leaf != nil { trail.removeLast() }
        leafID = leaf
        path = trail
        tabs = folders.filter { $0.parentID == trail.last?.id }
    }

    static func path(to id: UUID?, in folders: [PaperLibraryFolder]) -> [PaperLibraryFolder] {
        var trail: [PaperLibraryFolder] = []
        var current = id
        var visited: Set<UUID> = []
        while let id = current, visited.insert(id).inserted,
              let folder = folders.first(where: { $0.id == id }) {
            trail.append(folder)
            current = folder.parentID
        }
        return trail.reversed()
    }
}

struct PaperLibrarySidebar: View {
    @ObservedObject var library: PaperLibraryStore
    let context: PaperRecentContext
    let isActive: Bool
    let isVisible: Bool
    let isApplying: Bool
    let recentIDs: [UUID]
    let appliedID: UUID?
    var onUse: (PaperLibraryItem) -> Void
    var onAddLayer: ((PaperLibraryItem) -> Void)?
    var onImageReplaced: (PaperLibraryItem, CGImage, CGImage) -> Void
    var preferences: UserDefaults = .standard

    @State private var selectedFolderID: UUID?
    @State private var loadedKey: String?
    // Freeze the order while trying papers from history.
    @State private var recentSnapshot: [UUID]?
    @State private var form: PaperLibraryForm?
    @State private var deletion: PaperLibraryDeletion?
    @State private var cropItem: PaperLibraryItem?
    @State private var draggingPaper = false
    @State private var folderWheel = PaperFolderWheel()
    @State private var dropFeedback: PaperLibraryDropFeedback?

    private var canEdit: Bool { isVisible && isActive && !isApplying && !library.isBusy }
    private var browserKey: String { "paperLibrary.browser.\(context.rawValue).\(library.directory.path)" }
    private var scrollKey: String { browserKey + ".offset." + (selectedFolderID?.uuidString ?? "root") }

    private func browse(_ id: UUID?) {
        recentSnapshot = nil
        selectedFolderID = id
        preferences.set(id?.uuidString, forKey: browserKey)
    }

    private var currentItems: [PaperLibraryItem] {
        if let recentSnapshot {
            return recentSnapshot.compactMap { id in library.items.first { $0.id == id } }
        }
        guard let selectedFolderID else { return library.items }
        let children = Dictionary(grouping: library.folders, by: \.parentID)
        var included = Set<UUID>()
        var pending = [selectedFolderID]
        while let next = pending.popLast() {
            guard included.insert(next).inserted else { continue }
            pending.append(contentsOf: (children[next] ?? []).map(\.id))
        }
        return library.items.filter { $0.parentID.map(included.contains) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loadedKey == browserKey {
                libraryToolbar
                gallery
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: isVisible && isActive ? browserKey : nil, initial: true) { _, key in
            guard let key else {
                dropFeedback = nil
                draggingPaper = false
                return
            }
            if loadedKey != key {
                let saved = preferences.string(forKey: key).flatMap(UUID.init(uuidString:))
                selectedFolderID = library.folders.first { $0.id == saved }?.id
                recentSnapshot = nil
                loadedKey = key
            }
        }
        .sheet(item: $form) { form in
            PaperLibraryEditorView(form: form) { name, color, useImmediately in
                save(form, name: name, color: color, useImmediately: useImmediately)
            }
        }
        .sheet(item: $cropItem) { item in
            PaperCropEditorView(library: library, item: item) { savedItem, image, preview, asNew in
                if !asNew { onImageReplaced(savedItem, image, preview) }
            }
        }
        .alert("移到废纸篓", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })) {
            Button("取消", role: .cancel) { deletion = nil }
            Button("移到废纸篓", role: .destructive) { deletePending() }
        } message: {
            if let deletion {
                Text(deletion.isFolder
                     ? "将整个文件夹“\(deletion.name)”及其子文件夹和纸张移到废纸篓？发现其他文件时会停止操作。"
                     : "将“\(deletion.name)”移到废纸篓？")
            }
        }
        .alert("纸张", isPresented: Binding(get: { isActive && library.message != nil }, set: { if isActive && !$0 { library.message = nil } })) {
            Button("确定") { library.message = nil }
        } message: { Text(library.message ?? "") }
        .onChange(of: library.folders) { previous, current in
            guard loadedKey == browserKey, let selectedFolderID,
                  !current.contains(where: { $0.id == selectedFolderID }) else { return }
            let path = PaperFolderLevel.path(to: selectedFolderID, in: previous)
            let surviving = Set(current.map(\.id))
            browse(path.last { surviving.contains($0.id) }?.id)
        }
        .onChange(of: isActive) { _, active in
            if active {
                library.refreshFromDisk()
            } else {
                form = nil
                deletion = nil
                draggingPaper = false
                dropFeedback = nil
            }
        }
        .onAppear { if isActive { library.refreshFromDisk() } }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            if isActive { library.refreshFromDisk() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isActive { library.refreshFromDisk() }
        }
    }

    private var libraryToolbar: some View {
        let level = PaperFolderLevel(selection: selectedFolderID, folders: library.folders)
        return HStack(spacing: 5) {
            if recentSnapshot != nil {
                Button { recentSnapshot = nil } label: {
                    Label("最近使用", systemImage: "chevron.left")
                        .font(.callout.weight(.medium))
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("返回纸张分类")
                Spacer(minLength: 0)
            } else {
                if let folder = level.title {
                    backButton(folder, level: level)
                    Divider().frame(height: 14)
                }
                folderTab(nil, level: level)
                folderStrip(level)
            }
            Button {
                recentSnapshot = recentSnapshot == nil ? Array(recentIDs.prefix(PaperRecentHistory.limit)) : nil
            } label: {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(recentSnapshot == nil ? AppPalette.secondaryText : AppPalette.accent)
                    .frame(width: 22, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recentSnapshot == nil ? "最近使用" : "返回纸张分类")
            .accessibilityLabel("最近使用")
            .accessibilityAddTraits(recentSnapshot == nil ? [] : .isSelected)
            addMenu
        }
        .frame(height: 44)
        .padding(.horizontal, EditorStyle.padding)
        .background {
            if isActive && isVisible && recentSnapshot == nil {
                PaperWheelAnchor(wheel: folderWheel, isToolbar: true).allowsHitTesting(false)
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Button("导入图片…") {
                library.importPanel(into: selectedFolderID)
                if library.isImporting { recentSnapshot = nil }
            }
            Button("导入文件夹…") {
                library.importFolderPanel(into: selectedFolderID)
                if library.isImporting { recentSnapshot = nil }
            }
            Button("新建纯色纸张…") { openNewColor(in: selectedFolderID) }
            Divider()
            if let selectedFolderID {
                Button("新建子文件夹…") { openNewFolder(in: selectedFolderID) }
                Button("新建同级文件夹…") {
                    openNewFolder(in: library.folders.first { $0.id == selectedFolderID }?.parentID)
                }
            } else {
                Button("新建文件夹…") { openNewFolder(in: nil) }
            }
            Divider()
            if let selectedFolderID {
                Button("在访达中打开当前文件夹") { NSWorkspace.shared.open(library.url(for: selectedFolderID)) }
            }
            Button("在访达中打开纸张库") { NSWorkspace.shared.open(library.directory) }
        } label: {
            if library.isBusy {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else {
                Image(systemName: "plus").frame(width: 22, height: 22)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("导入、新建或在访达中打开").accessibilityLabel("添加纸张和文件夹")
        .disabled(!canEdit)
    }

    private func backButton(_ folder: PaperLibraryFolder, level: PaperFolderLevel) -> some View {
        let parent = level.parentID
        let dropping = dropFeedback == (parent.map(PaperLibraryDropFeedback.insideFolder) ?? .root)
        return dragRow(target: parent.map(PaperLibraryDropDestination.Target.breadcrumbFolder) ?? .root,
                       toolTip: level.fullPath,
                       ancestorMenu: PaperAncestorMenu(folders: Array(level.path.dropLast()), open: browse),
                       onClick: { _ in browse(parent) }) {
            Button { browse(parent) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    Text(folder.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(dropping ? AppPalette.accent : AppPalette.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回上级，当前路径为" + level.fullPath)
            .disabled(!canEdit)
        }
        .frame(width: min(82, textWidth(folder.name) + 16), height: 30)
    }

    private func textWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width)
    }

    private func tabWidth(_ title: String) -> CGFloat { min(100, textWidth(title) + 10) }

    private func folderStrip(_ level: PaperFolderLevel) -> some View {
        let width = level.tabs.reduce(CGFloat.zero) { $0 + tabWidth($1.name) + 5 } - 5
        return GeometryReader { geometry in
            HStack(spacing: 2) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 5) {
                            ForEach(level.tabs) { folder in
                                folderTab(folder, level: level).id(folder.id)
                            }
                        }
                        // Use the measured widths even before offscreen labels are mounted.
                        .frame(width: max(0, width), alignment: .leading)
                        .background(PaperWheelAnchor(wheel: folderWheel).allowsHitTesting(false))
                    }
                    .scrollIndicators(.never)
                    .onChange(of: level.leafID, initial: true) { _, leaf in
                        if let leaf { proxy.scrollTo(leaf) }
                    }
                }
                if width > geometry.size.width {
                    Menu {
                        ForEach(level.tabs) { folder in
                            Button(folder.name) { browse(folder.id) }
                        }
                    } label: {
                        Image(systemName: "chevron.down").font(.caption).frame(width: 18, height: 24)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("本级所有文件夹").accessibilityLabel("本级所有文件夹")
                }
            }
        }
        .frame(height: 30)
        .id(level.title?.id)
    }

    private func folderTab(_ folder: PaperLibraryFolder?, level: PaperFolderLevel) -> some View {
        let title = folder?.name ?? "全部"
        let id = folder?.id ?? level.title?.id
        let selected = id == selectedFolderID
        let dropping = dropFeedback == (id.map(PaperLibraryDropFeedback.insideFolder) ?? .root)
        return dragRow(target: id.map(PaperLibraryDropDestination.Target.folder) ?? .root,
                       node: folder.map { .folder($0.id) },
                       toolTip: folder.map { level.fullPath + " / " + $0.name } ?? level.fullPath + " 中的全部纸张",
                       onClick: { _ in browse(id) }) {
            Button { browse(id) } label: {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected || dropping ? AppPalette.accent : AppPalette.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if selected || dropping {
                            Capsule().fill(AppPalette.accent).frame(width: dropping ? 26 : 16, height: 2)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                if let folder { folderActions(folder) }
                else { Button("在访达中打开") { NSWorkspace.shared.open(library.url(for: id)) } }
            }
            .disabled(!canEdit)
        }
        .frame(width: tabWidth(title), height: 30)
    }

    private var gallery: some View {
        let items = currentItems
        let history = recentSnapshot != nil
        return ScrollView {
            LazyVStack(spacing: 0) {
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: history ? "clock" : "square.stack").font(.title2).foregroundStyle(.secondary)
                        Text(history ? "还没有使用过纸张" : "这里还没有纸张").font(.callout.weight(.medium))
                        if !history {
                            Text("纸张包请先解压，再选择要导入的文件夹。")
                                .font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Button("导入图片…") { library.importPanel(into: selectedFolderID) }
                                    .buttonStyle(.appSecondary)
                                Button("导入文件夹…") { library.importFolderPanel(into: selectedFolderID) }
                                    .buttonStyle(.appPrimary)
                            }
                            .controlSize(.small).disabled(!canEdit).padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 32)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(items) { item in
                            itemTile(item)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
            .padding(.horizontal, EditorStyle.padding)
            .padding(.bottom, EditorStyle.padding)
            // During initial layout macOS may briefly reserve a legacy scrollbar.
            // Keep the tile sizes stable without widening the surrounding inspector.
            .frame(width: EditorStyle.sidebarWidth)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .projectOverlayScrollbars()
            .background {
                if !history {
                    PaperScrollBookmark(key: scrollKey, preferences: preferences).allowsHitTesting(false)
                }
            }
        }
        .id(history ? "recent" : scrollKey)
    }

    private func dragRow<Content: View>(target: PaperLibraryDropDestination.Target,
                                       node: PaperLibraryDragNode? = nil,
                                       toolTip: String? = nil,
                                       ancestorMenu: PaperAncestorMenu? = nil,
                                       onClick: ((CGPoint) -> Void)? = nil,
                                       @ViewBuilder content: @escaping () -> Content) -> some View {
        PaperLibraryDragRow(library: library, target: target, node: node, toolTip: toolTip,
                            ancestorMenu: ancestorMenu,
                            isEnabled: canEdit && form == nil && deletion == nil && cropItem == nil,
                            onClick: onClick,
                            onDragState: { draggingPaper = $0 },
                            onFeedback: { feedback in
            if dropFeedback != feedback {
                withAnimation(.easeOut(duration: 0.12)) { dropFeedback = feedback }
            }
        }, onMove: browse, content: content)
    }

    @ViewBuilder private func folderActions(_ folder: PaperLibraryFolder) -> some View {
        Button("导入图片…") { browse(folder.id); library.importPanel(into: folder.id) }
        Button("新建子文件夹…") { openNewFolder(in: folder.id) }
        Button("新建同级文件夹…") { openNewFolder(in: folder.parentID) }
        Button("新建纯色纸张…") { browse(folder.id); openNewColor(in: folder.id) }
        Button("在访达中打开") { NSWorkspace.shared.open(library.url(for: folder.id)) }
        Divider()
        Button("重命名…") { form = .rename(folder) }
        Button("移到废纸篓…", role: .destructive) {
            deletion = PaperLibraryDeletion(id: folder.id, name: folder.name, isFolder: true)
        }
    }

    private func itemTile(_ item: PaperLibraryItem) -> some View {
        dragRow(target: .item(item.id), node: .item(item.id), onClick: { _ in onUse(item) }) {
            PaperLibraryTile(item: item, url: library.url(for: item), selected: appliedID == item.id,
                             enabled: canEdit, isDragging: draggingPaper) { onUse(item) }
            .contextMenu {
                if let onAddLayer {
                    Button("添加新纸张图层") { onAddLayer(item) }
                }
                if item.color == nil {
                    Button("裁剪…") { cropItem = item }
                }
                if recentSnapshot != nil || selectedFolderID != item.parentID {
                    Button("打开所在文件夹") { browse(item.parentID) }
                }
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([library.url(for: item)])
                }
                Divider()
                Button("重命名…") { form = .rename(item) }
                if item.color != nil {
                    Button("编辑颜色…") { form = .edit(item) }
                }
                if !library.folders.isEmpty { movePaperMenu(item.id) }
                Button("移到废纸篓…", role: .destructive) {
                    deletion = PaperLibraryDeletion(id: item.id, name: item.displayName, isFolder: false)
                }
            }
            .disabled(!canEdit)
        }
    }

    private func movePaperMenu(_ id: UUID) -> some View {
        Menu("移至") {
            Button("纸张库根目录") { movePaper(id, to: nil) }
            ForEach(library.folders) { folder in
                Button(folderPath(folder.id)) { movePaper(id, to: folder.id) }
            }
        }
    }

    private func movePaper(_ id: UUID, to parentID: UUID?) {
        if library.moveItem(id: id, to: parentID) { browse(parentID) }
    }

    private func folderPath(_ id: UUID) -> String {
        PaperFolderLevel.path(to: id, in: library.folders).map(\.name).joined(separator: " / ")
    }

    private func openNewFolder(in parentID: UUID?) {
        form = .newFolder(parentID: parentID)
    }

    private func openNewColor(in parentID: UUID?) {
        form = .newColor(parentID: parentID)
    }

    private func save(_ form: PaperLibraryForm, name: String, color: NSColor, useImmediately: Bool) -> String? {
        library.message = nil
        var saved = false
        var itemToUse: PaperLibraryItem?
        switch form.kind {
        case .newFolder:
            if let id = library.createFolder(named: name, parentID: form.parentID) {
                saved = true
                browse(id)
            }
        case .newColor:
            if let item = library.createColor(named: name, color: color, parentID: form.parentID) {
                itemToUse = item
                saved = true
                recentSnapshot = nil
            }
        case .renameFolder:
            if let id = form.targetID { saved = library.renameFolder(id: id, to: name) }
        case .renameItem:
            if let id = form.targetID { saved = library.renameItem(id: id, to: name) }
        case .editColor:
            if let id = form.targetID, let item = library.updateColorPaper(id: id, name: name, color: color) {
                itemToUse = item
                saved = true
            }
        }
        guard saved else {
            let error = library.message ?? "未能保存，请重试。"
            library.message = nil
            return error
        }
        self.form = nil
        if useImmediately, let itemToUse { onUse(itemToUse) }
        return nil
    }

    private func deletePending() {
        guard let deletion else { return }
        if deletion.isFolder { library.removeFolder(id: deletion.id) }
        else { library.removeItem(id: deletion.id) }
        self.deletion = nil
    }
}

/// The toolbar and the scrolling tabs have different bounds. Keep the pinned
/// buttons in the wheel region without overlaying their click or drop targets.
final class PaperFolderWheel {
    weak var toolbar: NSView?
    weak var tabs: NSView?
    private var monitor: Any?

    func attachToolbar(_ view: NSView) {
        toolbar = view
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = event.window, window === self.toolbar?.window,
                  window.attachedSheet == nil, !event.modifierFlags.contains(.control) else { return event }
            let handled = self.scroll(at: event.locationInWindow, x: event.scrollingDeltaX,
                                      y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
            return handled ? nil : event
        }
    }

    func detachToolbar(_ view: NSView) {
        guard toolbar === view else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        toolbar = nil
    }

    func scroll(at windowPoint: CGPoint, x: CGFloat, y: CGFloat, precise: Bool) -> Bool {
        guard abs(y) > abs(x), let toolbar, !toolbar.isHiddenOrHasHiddenAncestor,
              toolbar.bounds.intersection(toolbar.visibleRect).contains(toolbar.convert(windowPoint, from: nil)),
              let scroll = tabs?.enclosingScrollView, scroll.window === toolbar.window,
              let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let limit = document.bounds.width - clip.bounds.width
        guard limit > 0 else { return false }
        let delta = precise ? y : y * 32
        let next = min(limit, max(0, clip.bounds.minX - delta))
        document.scroll(CGPoint(x: next, y: clip.bounds.minY))
        return true
    }
}

private struct PaperWheelAnchor: NSViewRepresentable {
    let wheel: PaperFolderWheel
    var isToolbar = false

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        if isToolbar { wheel.attachToolbar(view) } else { wheel.tabs = view }
        return view
    }

    func makeCoordinator() -> PaperFolderWheel { wheel }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: PaperFolderWheel) {
        coordinator.detachToolbar(view)
    }
}

/// SwiftUI's item-based scrolling on macOS 14 loses a partially visible first row.
/// Save the native clip offset for this editor, library and folder instead.
private struct PaperScrollBookmark: NSViewRepresentable {
    let key: String
    let preferences: UserDefaults

    func makeNSView(context: Context) -> Marker { Marker(key: key, preferences: preferences) }
    func updateNSView(_ view: Marker, context: Context) {}
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.disconnect() }

    final class Marker: NSView {
        let key: String
        let preferences: UserDefaults
        private var observer: AnyCancellable?
        private var pendingOffset: CGFloat?

        init(key: String, preferences: UserDefaults) {
            self.key = key
            self.preferences = preferences
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { disconnect(); return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard observer == nil, window != nil, let scroll = enclosingScrollView,
                  let document = scroll.documentView else { return }
            scroll.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let y = min(preferences.double(forKey: key), max(0, document.bounds.height - clip.bounds.height))
            document.scroll(CGPoint(x: 0, y: y))
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: clip)
                .compactMap { [weak clip] _ in clip?.bounds.minY }
                .removeDuplicates()
                .handleEvents(receiveOutput: { [weak self] in self?.pendingOffset = max(0, $0) })
                .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.save() }
        }

        private func save() {
            if let pendingOffset {
                preferences.set(pendingOffset, forKey: key)
                self.pendingOffset = nil
            }
        }

        func disconnect() {
            observer = nil
            save()
        }
    }
}

private struct PaperLibraryDeletion {
    let id: UUID
    let name: String
    let isFolder: Bool
}

private struct PaperLibraryForm: Identifiable {
    enum Kind { case newFolder, newColor, renameFolder, renameItem, editColor }
    let id = UUID()
    let kind: Kind
    let title: String
    var parentID: UUID?
    var targetID: UUID?
    var name = ""
    var color = NSColor.white
    var hasColor: Bool { kind == .newColor || kind == .editColor }

    static func newFolder(parentID: UUID?) -> Self {
        Self(kind: .newFolder, title: parentID == nil ? "新建文件夹" : "新建子文件夹", parentID: parentID)
    }
    static func newColor(parentID: UUID?) -> Self { Self(kind: .newColor, title: "新建纯色纸张", parentID: parentID) }
    static func rename(_ folder: PaperLibraryFolder) -> Self {
        Self(kind: .renameFolder, title: "重命名文件夹", targetID: folder.id, name: folder.name)
    }
    static func rename(_ item: PaperLibraryItem) -> Self {
        Self(kind: .renameItem, title: "重命名纸张", targetID: item.id, name: item.displayName)
    }
    static func edit(_ item: PaperLibraryItem) -> Self {
        Self(kind: .editColor, title: "编辑纯色纸张", targetID: item.id, name: item.displayName,
             color: item.color?.nsColor ?? .white)
    }
}

private struct PaperLibraryEditorView: View {
    let form: PaperLibraryForm
    let onSave: (String, NSColor, Bool) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var color: Color
    @State private var hex: String
    @State private var saveError: String?
    @FocusState private var nameFocused: Bool

    init(form: PaperLibraryForm, onSave: @escaping (String, NSColor, Bool) -> String?) {
        self.form = form; self.onSave = onSave
        _name = State(initialValue: form.name)
        _color = State(initialValue: Color(nsColor: form.color))
        _hex = State(initialValue: Self.hex(form.color))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !trimmedName.isEmpty && (!form.hasColor || Self.parseHex(hex) != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(form.title).font(.headline)
            TextField("名称", text: $name).textFieldStyle(.appRoundedBorder).focused($nameFocused)
                .onSubmit { if valid { save(use: false) } }
            if form.kind == .newFolder {
                Text("在访达中也能看到这个文件夹。可将纸张拖到文件夹名称上进行整理。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if form.hasColor {
                RoundedRectangle(cornerRadius: 8).fill(color)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    .frame(height: 100)
                HStack(spacing: 12) {
                    ColorPicker("颜色", selection: $color, supportsOpacity: false)
                    TextField("#FFFFFF", text: $hex)
                        .font(.system(.body, design: .monospaced))
                        .textFieldStyle(.appRoundedBorder).frame(width: 96)
                        .accessibilityLabel("十六进制颜色")
                }
                .onChange(of: color) { _, value in
                    let value = Self.hex(NSColor(value))
                    if hex.uppercased() != value { hex = value }
                }
                .onChange(of: hex) { _, value in
                    if let parsed = Self.parseHex(value), Self.hex(NSColor(color)) != Self.hex(parsed) {
                        color = Color(nsColor: parsed)
                    }
                }
                if Self.parseHex(hex) == nil {
                    Text("请输入六位颜色值，例如 #F2EBDD。")
                        .font(.caption).foregroundStyle(.red)
                }
            }
            if let saveError {
                Text(saveError)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") { save(use: false) }.disabled(!valid)
                    .keyboardShortcut(.defaultAction)
                if form.hasColor {
                    Button("保存并使用") { save(use: true) }
                        .buttonStyle(.appPrimary).disabled(!valid)
                }
            }
        }
        .padding(20).frame(width: 340)
        .onAppear { nameFocused = true }
    }

    private func save(use: Bool) {
        saveError = onSave(trimmedName, Self.parseHex(hex) ?? NSColor(color), use)
    }

    private static func hex(_ value: NSColor) -> String {
        let rgb = value.usingColorSpace(.deviceRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    private static func parseHex(_ value: String) -> NSColor? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return nil }
        return NSColor(deviceRed: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

private struct PaperLibraryThumbnail: View {
    let item: PaperLibraryItem
    let url: URL
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(AppPalette.surface)
            if let color = item.color {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: color.nsColor))
            } else if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit().padding(2)
            } else {
                Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary, lineWidth: 0.5))
        .task(id: "\(url.path)/\(item.contentRevision ?? "")") {
            guard item.color == nil else { thumbnail = nil; return }
            let pixels = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 192
                ] as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            thumbnail = pixels.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
        }
    }
}

private struct PaperLibraryTile: View {
    let item: PaperLibraryItem
    let url: URL
    let selected: Bool
    let enabled: Bool
    let isDragging: Bool
    let onUse: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onUse) {
            PaperLibraryThumbnail(item: item, url: url)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AppPalette.accent.opacity(selected ? 1 : (hovering ? 0.55 : 0)),
                                      lineWidth: selected ? 2 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            PaperLibraryHoverAnchor(item: item, url: url, show: hovering && enabled && !isDragging)
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .accessibilityLabel(item.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("单击使用此纸张，右键可重命名、移动或删除")
        .disabled(!enabled)
    }
}

private struct PaperLibraryHoverAnchor: NSViewRepresentable {
    let item: PaperLibraryItem
    let url: URL
    let show: Bool

    func makeNSView(context: Context) -> PaperLibraryHoverView { PaperLibraryHoverView() }
    func updateNSView(_ view: PaperLibraryHoverView, context: Context) {
        view.update(item: item, url: url, show: show)
    }
    static func dismantleNSView(_ view: PaperLibraryHoverView, coordinator: ()) { view.hidePreview() }
}

private final class PaperLibraryPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PaperLibraryHoverView: NSView {
    private var request: Task<Void, Never>?
    private var panel: PaperLibraryPreviewPanel?
    private var shownItem: PaperLibraryItem?
    private var shouldShow = false
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(item: PaperLibraryItem, url: URL, show: Bool) {
        guard show else { hidePreview(); return }
        guard !shouldShow || shownItem != item else { return }
        hidePreview()
        shouldShow = true
        shownItem = item
        request = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, self.shouldShow else { return }
            var image: NSImage?
            if item.color == nil {
                let key = "\(url.path)/\(item.contentRevision ?? "")" as NSString
                image = Self.cache.object(forKey: key)
                if image == nil {
                    let pixels = await Task.detached(priority: .userInitiated) { Self.thumbnail(at: url) }.value
                    guard !Task.isCancelled, self.shouldShow, self.shownItem == item else { return }
                    if let pixels {
                        let decoded = NSImage(cgImage: pixels, size: CGSize(width: pixels.width, height: pixels.height))
                        Self.cache.setObject(decoded, forKey: key, cost: pixels.bytesPerRow * pixels.height)
                        image = decoded
                    }
                }
            }
            guard !Task.isCancelled, self.shouldShow, self.shownItem == item else { return }
            self.present(item: item, image: image)
        }
    }

    func hidePreview() {
        NotificationCenter.default.removeObserver(self)
        shouldShow = false
        shownItem = nil
        request?.cancel()
        request = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hidePreview() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func present(item: PaperLibraryItem, image: NSImage?) {
        guard let window, window.isKeyWindow, !visibleRect.isEmpty else { return }
        let size = CGSize(width: 280, height: 320)
        let panel = PaperLibraryPreviewPanel(contentRect: CGRect(origin: .zero, size: size),
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PaperLibraryHoverPreview(item: item, image: image))
        panel.appearance = window.effectiveAppearance
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        // Keep the grid clear so the pointer can move directly to the next paper.
        let leftEdge = enclosingScrollView.map { window.convertToScreen($0.convert($0.bounds, to: nil)).minX }
            ?? anchor.minX
        let left = leftEdge - size.width - 10
        let x = left >= screen.minX + 8 ? left : min(anchor.maxX + 10, screen.maxX - size.width - 8)
        let y = min(max(screen.minY + 8, anchor.midY - size.height / 2), screen.maxY - size.height - 8)
        panel.setFrameOrigin(CGPoint(x: x, y: y))
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        NotificationCenter.default.addObserver(self, selector: #selector(dismissPreview),
                                               name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(dismissPreview),
                                               name: NSWindow.didResizeNotification, object: window)
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(dismissPreview),
                                                       name: NSView.boundsDidChangeNotification, object: clip)
            }
            ancestor = view.superview
        }
    }

    @objc private func dismissPreview(_ notification: Notification) { hidePreview() }

    nonisolated private static func thumbnail(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 560,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

private struct PaperLibraryHoverPreview: View {
    let item: PaperLibraryItem
    let image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(AppPalette.surface)
                if let color = item.color {
                    Rectangle().fill(Color(nsColor: color.nsColor)).padding(1)
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Label("无法预览此图片", systemImage: "photo")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(item.displayName).font(.callout.weight(.medium)).lineLimit(2)
            Text(item.color == nil ? "单击使用此纸张" : "纯色纸张 · 单击使用")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280, height: 320)
        .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AppPalette.border.opacity(0.5), lineWidth: 0.5))
    }
}
