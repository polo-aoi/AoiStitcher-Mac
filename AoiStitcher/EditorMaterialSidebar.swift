import SwiftUI
import AppKit

private enum MaterialSidebarLayout {
    static let railWidth: CGFloat = 38
    static let headerHeight: CGFloat = 44
    static let listTrailingInset: CGFloat = 15
}

/// The three editors sit in one split view so scrolling, selection and column
/// width survive a change of tool without recreating any editor.
struct EditorMaterialSplit<Content: View>: View {
    @ObservedObject var library: ProjectLibraryStore
    let workspace: String
    let isBusy: Bool
    @ViewBuilder var content: () -> Content
    @EnvironmentObject private var navigation: ProjectMaterialNavigation
    @AppStorage("editor.materialWidth") private var width = 244.0
    @AppStorage("editor.materialExpanded") private var expanded = true
    private var active: Bool { workspace != "library" }

    var body: some View {
        HStack(spacing: 0) {
            if !expanded {
                AppPalette.background.frame(width: MaterialSidebarLayout.railWidth)
                Divider()
            }
            ProjectSidebarSplit(isPresented: expanded, width: $width, edge: .leading,
                                sidebarMinimum: 188, sidebarMaximum: 390,
                                contentMinimum: EditorStyle.sidebarWidth + 462) {
                EditorMaterialSidebar(library: library, workspace: workspace,
                                      isEnabled: active && expanded && !isBusy,
                                      expanded: expanded)
            } content: {
                content()
            }
        }
        .overlay(alignment: .topLeading) {
            let label: LocalizedStringKey = expanded ? "收起素材栏" : "展开素材栏"
            Button { expanded.toggle() } label: {
                Image(systemName: "sidebar.left").frame(width: 18, height: 20)
            }
            .buttonStyle(.appToolbar)
            .accessibilityLabel(label).help(label)
            .frame(width: MaterialSidebarLayout.railWidth, height: MaterialSidebarLayout.headerHeight)
        }
        .onChange(of: active, initial: true) { _, active in
            if active, !navigation.selection.ids.isEmpty { expanded = true }
        }
    }
}

struct EditorMaterialSelection: Equatable {
    enum Filter: String { case grouped = "已分组", loose = "未分组" }
    var filter: Filter = .grouped
    var groupID: UUID?
    var ids: Set<UUID> = []
    var wholeGroup = false
    private var anchor: UUID?

    mutating func show(_ newFilter: Filter) {
        self = Self()
        filter = newFilter
    }

    /// A group header and its photos are different drag handles. Even after
    /// revealing a whole group, a thumbnail can still be dragged individually.
    mutating func chooseGroup(_ group: ProjectPhotoGroup) {
        show(.grouped)
        groupID = group.id
        wholeGroup = true
    }

    mutating func choose(_ id: UUID, in group: UUID?, order: [UUID], modifiers: NSEvent.ModifierFlags) {
        if groupID != group || wholeGroup { show(group == nil ? .loose : .grouped) }
        groupID = group
        if modifiers.contains(.shift), let anchor,
           let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            let range = Set(order[min(a, b)...max(a, b)])
            ids = modifiers.contains(.command) ? ids.union(range) : range
        } else {
            if modifiers.contains(.command) || modifiers.contains(.shift) {
                if !ids.insert(id).inserted { ids.remove(id) }
            } else {
                ids = [id]
            }
            anchor = id
        }
    }

    func dragging(_ id: UUID, order: [UUID]) -> [UUID] {
        ids.contains(id) ? order.filter(ids.contains) : [id]
    }

    mutating func reveal(_ selection: ProjectMaterialNavigation.Selection,
                         groups: [ProjectPhotoGroup], loose: [UUID]) -> UUID? {
        if let group = groups.first(where: { $0.id == selection.groupID }),
           !selection.ids.isDisjoint(with: group.assetIDs) {
            chooseGroup(group)
            if selection.wholeGroup && selection.ids == Set(group.assetIDs) { return group.id }
            wholeGroup = false
            ids = selection.ids.intersection(group.assetIDs)
            anchor = group.assetIDs.first(where: ids.contains)
            // The whole row is visible together, even for a partial selection.
            return group.id
        }
        if let first = loose.first(where: selection.ids.contains) {
            show(.loose)
            ids = selection.ids.intersection(loose)
            anchor = first
            return first
        }
        show(groups.isEmpty ? .loose : (loose.isEmpty ? .grouped : filter))
        return nil
    }
}

private struct EditorMaterialSidebar: View {
    @ObservedObject var library: ProjectLibraryStore
    let workspace: String
    let isEnabled: Bool
    let expanded: Bool
    @EnvironmentObject private var navigation: ProjectMaterialNavigation
    @AppStorage("editor.materialThumbnail") private var thumbnail = 92.0
    @State private var selection = EditorMaterialSelection()
    @State private var catalog = ProjectMaterialCatalog()
    @State private var loose: [UUID] = []
    @State private var revealTarget: UUID?
    private var active: Bool { workspace != "library" }
    private var groups: [ProjectPhotoGroup] { library.currentProject?.groups ?? [] }
    private var grouped: Bool { selection.filter == .grouped }
    private var isEmpty: Bool { grouped ? groups.isEmpty : loose.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("素材").font(.headline)
                Spacer(minLength: 0)
                Button(action: toggleFilter) {
                    HStack(spacing: 6) {
                        Text(selection.filter.rawValue)
                        Image(systemName: "arrow.left.arrow.right").font(.caption)
                    }
                }
                .buttonStyle(.appSecondary).controlSize(.small)
                .accessibilityLabel("素材范围")
                .accessibilityValue(Text(selection.filter.rawValue))
                .help(grouped ? "切换到未分组" : "切换到已分组")
            }
            .padding(.leading, MaterialSidebarLayout.railWidth)
            .padding(.trailing, 10)
            .frame(height: MaterialSidebarLayout.headerHeight)
            HStack(spacing: 8) {
                Image(systemName: "photo").font(.caption)
                AppSlider(value: $thumbnail, in: 48...152, step: 4)
                    .controlSize(.small).accessibilityLabel("素材缩略图大小")
                Image(systemName: "photo").font(.title3)
            }
            .foregroundStyle(AppPalette.secondaryText)
            .padding(.horizontal, 12).frame(height: 28).padding(.bottom, 6)
            Divider()
            // Keep each lazy scroll view mounted so it retains its exact position.
            ZStack {
                if !groups.isEmpty { materialList(.grouped) }
                if !loose.isEmpty { materialList(.loose) }
                if isEmpty { emptyState }
            }
        }
        .background(AppPalette.background)
        .onChange(of: active, initial: true) { _, active in
            guard active else { return }
            refresh()
            revealTarget = selection.reveal(navigation.selection, groups: groups, loose: loose)
        }
        .onChange(of: library.currentProject?.modifiedAt) { _, _ in
            if active { refresh() }
        }
    }

    private func toggleFilter() {
        selection.show(grouped ? .loose : .grouped)
        revealTarget = nil
    }

    private func refresh() {
        catalog = ProjectMaterialCatalog(library.currentProject)
        loose = catalog.materialAssets.map(\.id)
        selection.ids.formIntersection(catalog.assetIDs)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: grouped ? "photo.stack" : "photo.on.rectangle")
                .font(.title).foregroundStyle(AppPalette.secondaryText)
            Text(catalog.assets.isEmpty ? "还没有项目素材" : (grouped ? "还没有照片组" : "照片已全部分组"))
                .font(.headline)
            if catalog.assets.isEmpty {
                Text("在「项目素材」中导入照片，或直接从访达拖入画布。")
                    .font(.callout).foregroundStyle(AppPalette.secondaryText)
            } else {
                if grouped {
                    Text("在「项目素材」中选图，按回车创建照片组。")
                        .font(.callout).foregroundStyle(AppPalette.secondaryText)
                }
                Button(grouped ? "查看未分组照片" : "查看照片组", action: toggleFilter)
                    .controlSize(.small)
            }
        }
        .padding(12).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func materialList(_ filter: EditorMaterialSelection.Filter) -> some View {
        let visible = filter == selection.filter
        return ScrollViewReader { proxy in
            let target = visible && active && expanded ? revealTarget : nil
            ScrollView {
                LazyVStack(spacing: 10) {
                    if filter == .grouped {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                groupHandle(group)
                                photos(group.assetIDs, group: group.id)
                            }
                            .padding(7)
                            .background(AppPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                let selected = selection.wholeGroup && selection.groupID == group.id
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(selected ? AppPalette.accent : AppPalette.border,
                                                  lineWidth: selected ? 2 : 1)
                                    .allowsHitTesting(false)
                            }
                            .id(group.id)
                        }
                    } else {
                        photos(loose, group: nil)
                    }
                }
                .padding([.vertical, .leading], 8)
                // Keep the scroller's hit area clear of thumbnails at every sidebar width.
                .padding(.trailing, MaterialSidebarLayout.listTrailingInset)
                .projectOverlayScrollbars(verticalThumbStyle: .materialSidebar)
            }
            // Wait for layout so the lazy stack has registered its scroll targets.
            .onGeometryChange(for: UUID?.self) { geometry in
                geometry.size.width > 0 && geometry.size.height > 0 ? target : nil
            } action: { id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: filter == .grouped ? .top : .center)
                revealTarget = nil
            }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }

    private func groupHandle(_ group: ProjectPhotoGroup) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.stack").foregroundStyle(AppPalette.accent)
            Text("\(group.assetIDs.count) 张").monospacedDigit().fontWeight(.medium)
            Spacer(minLength: 0)
            Text("拖动整组").foregroundStyle(AppPalette.secondaryText)
            Image(systemName: "line.3.horizontal").foregroundStyle(AppPalette.secondaryText)
        }
        .font(.callout).padding(.horizontal, 3).frame(height: 24)
        .overlay {
            EditorMaterialHandle(thumbnail: group.assetIDs.first.flatMap { catalog.byID[$0] }
                .flatMap { library.cachedThumbnail(for: $0) },
                onClick: { _ in selection.chooseGroup(group) },
                makeBatch: { batch(group.assetIDs, from: .grouped) })
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("拖动整组，共 \(group.assetIDs.count) 张照片")
        .help("拖动此栏，将整组照片按顺序放入画布")
    }

    @ViewBuilder private func photos(_ order: [UUID], group: UUID?) -> some View {
        let size = min(152, max(48, CGFloat(thumbnail)))
        let filter: EditorMaterialSelection.Filter = group == nil ? .loose : .grouped
        let photos = ForEach(order, id: \.self) { id in
            if let asset = catalog.byID[id] {
                EditorMaterialPhoto(library: library, asset: asset, gridHeight: group == nil ? size : nil,
                                    isActive: active && expanded && filter == selection.filter,
                                    selected: selection.ids.contains(id),
                                    onClick: { selection.choose(id, in: group, order: order, modifiers: $0) },
                                    makeBatch: { batch(selection.dragging(id, order: order), from: filter) })
                    .id(id)
            }
        }
        if group != nil {
            EditorMaterialRow(maxHeight: size) { photos }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 5)], spacing: 5) { photos }
        }
    }

    private func batch(_ ids: [UUID], from filter: EditorMaterialSelection.Filter) -> EditorMaterialBatch? {
        guard isEnabled, filter == selection.filter,
              let projectID = library.currentProject?.id, !ids.isEmpty else { return nil }
        return EditorMaterialBatch(projectID: projectID, workspace: workspace, assetIDs: ids)
    }
}

nonisolated private struct PhotoAspectRatio: LayoutValueKey {
    // Reserve portrait height while loading so a newly revealed row rarely grows offscreen.
    static let defaultValue: CGFloat = 2.0 / 3.0
}

/// The slider caps the common height. Every row shrinks to fit the sidebar.
private struct EditorMaterialRow: Layout {
    let maxHeight: CGFloat

    private func dimensions(_ subviews: Subviews, width: CGFloat?) -> (size: CGSize, spacing: CGFloat) {
        guard !subviews.isEmpty else { return (.zero, 0) }
        let totalRatio = subviews.reduce(CGFloat.zero) { $0 + $1[PhotoAspectRatio.self] }
        let available = width ?? .infinity
        // Keep at least 80% of a very dense row for the photos themselves.
        let spacing = min(4, available / (5 * CGFloat(subviews.count)))
        let gaps = spacing * CGFloat(subviews.count - 1)
        let height = min(maxHeight, (available - gaps) / totalRatio)
        return (CGSize(width: height * totalRatio + gaps, height: height), spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        dimensions(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = dimensions(subviews, width: bounds.width)
        var x = bounds.minX
        for photo in subviews {
            let width = row.size.height * photo[PhotoAspectRatio.self]
            photo.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                        proposal: ProposedViewSize(width: width, height: row.size.height))
            x += width + row.spacing
        }
    }
}

private struct EditorMaterialPhoto: View {
    let library: ProjectLibraryStore
    let asset: ProjectAsset
    let gridHeight: CGFloat?
    let isActive: Bool
    let selected: Bool
    let onClick: (NSEvent.ModifierFlags) -> Void
    let makeBatch: () -> EditorMaterialBatch?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ProjectThumbnailRefresh(library: library, assets: [asset], isActive: isActive) { thumbnails, report in
            let image = thumbnails[asset.id]
            let ratio = image.map { $0.size.width / $0.size.height } ?? PhotoAspectRatio.defaultValue
            ZStack {
                if gridHeight != nil {
                    RoundedRectangle(cornerRadius: 6).fill(AppPalette.background)
                }
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(gridHeight == nil ? 0 : 3)
                } else if gridHeight == nil {
                    Image(systemName: "photo").resizable().scaledToFit()
                        .frame(maxWidth: 16, maxHeight: 16).foregroundStyle(AppPalette.secondaryText)
                } else {
                    Image(systemName: "photo").foregroundStyle(AppPalette.secondaryText)
                }
                if selected {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(AppPalette.accent, lineWidth: 2)
                }
                EditorMaterialHandle(thumbnail: image, onClick: onClick, makeBatch: makeBatch)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).frame(height: gridHeight)
            .help(asset.name)
            .accessibilityElement(children: .ignore).accessibilityLabel(asset.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onGeometryChange(for: Int.self) { geometry in
                let edge = gridHeight ?? max(geometry.size.width, geometry.size.height)
                return max(1, Int((edge * scale).rounded(.up)))
            } action: { value in
                report(ProjectThumbnailDemand(visibleIDs: [asset.id], prefetchIDs: [], maximumPixelSize: value))
            }
            .layoutValue(key: PhotoAspectRatio.self, value: ratio)
        }
    }
}
