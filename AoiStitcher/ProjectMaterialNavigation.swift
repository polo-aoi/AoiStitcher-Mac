import Foundation
import Combine

/// The library hands the editors a location to reveal, never an import request.
@MainActor final class ProjectMaterialNavigation: ObservableObject {
    struct Selection: Equatable {
        var ids: Set<UUID> = []
        var groupID: UUID?
        var wholeGroup = false
    }

    @Published var selection = Selection()
    var selectionCount: Int { selection.ids.count }

    func selectWorkspace(_ destination: String, from current: String) -> String {
        destination == "library" || AppWorkspace(rawValue: destination) != nil ? destination : current
    }

    func reset() { selection = Selection() }
}
