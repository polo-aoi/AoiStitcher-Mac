import SwiftUI

/// The selection may belong to either pane. Use the same eligibility as
/// the group button so selecting an entire row never offers Return again.
enum ProjectMaterialGuidance: Equatable {
    case empty, ready, allGrouped
    case materials(Int)
    case groupMembers(Int)
    case wholeGroup(Int)

    init(hasPhotos: Bool, hasMaterials: Bool, selectedCount: Int, inGroup: Bool, canCreate: Bool) {
        guard hasPhotos else { self = .empty; return }
        if selectedCount > 0, inGroup {
            self = canCreate ? .groupMembers(selectedCount) : .wholeGroup(selectedCount)
        } else if selectedCount > 0, hasMaterials, canCreate {
            self = .materials(selectedCount)
        } else {
            self = hasMaterials ? .ready : .allGrouped
        }
    }

    var offersQuickGroup: Bool {
        switch self {
        case .materials, .groupMembers: true
        default: false
        }
    }
}

enum ProjectPhotoDropTarget: Equatable {
    case divider, insertion, group(UUID)
}

struct ProjectMaterialToolbar<ThumbnailControls: View>: View {
    @Environment(\.isDraggingProjectPhotos) private var draggingPhotos
    let guidance: ProjectMaterialGuidance
    let groupCount: Int
    let dropTarget: ProjectPhotoDropTarget?
    let placement: QuickGroupPlacement
    var isImporting: Bool
    var onImport: () -> Void
    @ViewBuilder var thumbnailControls: () -> ThumbnailControls

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onImport) { Label("导入素材", systemImage: "plus") }
                .buttonStyle(.appPrimary)
                .disabled(isImporting)
            if isImporting { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            thumbnailControls()
        }
        .overlay {
            selectionHint
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(AppPalette.secondaryText)
                .lineLimit(1)
                .accessibilityIdentifier("project-material-guidance")
                .allowsHitTesting(false)
        }
        .modifier(HideDuringProjectPhotoDrag())
        .overlay {
            if draggingPhotos {
                dragHint
                    .font(.callout.weight(.medium))
                    .foregroundStyle(dropTarget == nil ? AppPalette.secondaryText : AppPalette.text)
                    .lineLimit(1)
                    .accessibilityIdentifier("project-material-drop-hint")
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if draggingPhotos {
                Text("Esc 取消").font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var selectionHint: some View {
        switch guidance {
        case .empty:
            EmptyView()
        case .ready:
            Text("选中照片后，按回车或点「拼一组」")
        case .allGrouped:
            Text("照片已全部分组")
        case .materials(let count):
            HStack(spacing: 7) {
                Text("已选择 \(count) 张").fontWeight(.medium).foregroundStyle(AppPalette.text)
                Text("·")
                if groupCount == 0 {
                    Text("拖到右侧空白处，或按回车建组")
                } else {
                    Text("拖入右侧照片组，或按回车建组")
                }
            }
            .accessibilityElement(children: .combine)
        case .groupMembers(let count):
            Text("组内已选 \(count) 张 · 按回车拆成新组")
        case .wholeGroup(let count):
            if groupCount > 1 {
                Text("已选整组 \(count) 张 · 拖动组左侧的点阵调整顺序")
            } else {
                Text("已选整组 \(count) 张")
            }
        }
    }

    @ViewBuilder private var dragHint: some View {
        switch dropTarget {
        case .divider:
            Text("快速拼组 · 新组放在列表\(placement.title)")
        case .insertion:
            Text(groupCount == 0 ? "松手创建第一个照片组" : "松手在横线处新建一组")
        case .group:
            Text("松手加入这个照片组")
        case nil:
            if groupCount == 0 {
                Text("拖到右侧空白处建组")
            } else if case .wholeGroup = guidance {
                Text("拖到左侧可移回素材区")
            } else if case .groupMembers = guidance {
                Text("组内拖动可排序 · 拖到左侧可移回素材区")
            } else if groupCount == 1 {
                Text("拖到组的上沿或下沿建组 · 拖入组内追加照片")
            } else {
                Text("拖到两组之间插入新组 · 拖入组内追加照片")
            }
        }
    }
}
