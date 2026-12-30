#!/bin/zsh
set -euo pipefail
library_project_root="$(cd "$(dirname "$0")/.." && pwd)"
library_test_dir="$(mktemp -d /tmp/aoistitcher-library-tests.XXXXXX)"
trap 'rm -rf "$library_test_dir"' EXIT

# Compile the source graph, then check data, rendering, SwiftUI layout, navigation and file panels.
# UI checks use hidden or transparent test windows and disposable project directories.
cat > "$library_test_dir/ProjectLibraryTestMain.swift" <<'SWIFT'
import Foundation

@main struct ProjectLibraryTestMain {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let settingsPresentationChecks = try await SettingsPresentationRegressionTests.run()
        print("Settings presentation: \(settingsPresentationChecks) checks passed")
        let controlChecks = try await AppValueControlsRegressionTests.run()
        print("Slider and switch interactions: \(controlChecks) checks passed")
        let guideChecks = try GuideRegressionTests.run()
        print("Interactive setup: \(guideChecks) checks passed")
        let checks = try await ProjectLibraryRegressionTests.run()
        print("Project library: \(checks) checks passed")
        let sourceChecks = try await ProjectSourceLocationRegressionTests.run()
        print("Project source locations: \(sourceChecks) checks passed")
        let orderingChecks = try ProjectHomeOrderingRegressionTests.run()
        print("Project home ordering: \(orderingChecks) checks passed")
        let gridChecks = try ProjectMaterialGridRegressionTests.run()
        print("Material grid: \(gridChecks) checks passed")
        let groupChecks = try ProjectPhotoGroupInteractionTests.run()
        print("Photo group interaction: \(groupChecks) checks passed")
        let blankChecks = try await ProjectGroupBlankSelectionTests.run()
        print("Group blank selection: \(blankChecks) checks passed")
        let blankDropChecks = try await ProjectGroupBlankDropTests.run()
        print("Group blank drop: \(blankDropChecks) checks passed")
        let transferChecks = try ProjectPhotoTransferRegressionTests.run()
        print("Photo transfers: \(transferChecks) checks passed")
        let selectionChecks = try ProjectMaterialSelectionRegressionTests.run()
        print("Material selection: \(selectionChecks) checks passed")
        let layoutChecks = try ProjectPhotoGroupLayoutRegressionTests.run()
        print("Photo group layout: \(layoutChecks) checks passed")
        let thumbnailChecks = try await ProjectThumbnailCacheRegressionTests.run()
        print("Thumbnail cache: \(thumbnailChecks) checks passed")
        let renderingChecks = try ProjectThumbnailRenderingRegressionTests.run()
        print("Thumbnail rendering: \(renderingChecks) checks passed")
        let scopeChecks = try await ProjectThumbnailScopeRegressionTests.run()
        print("Thumbnail scoped updates: \(scopeChecks) checks passed")
        let preferenceChecks = try PreferencesRegressionTests.run()
        print("Preferences: \(preferenceChecks) checks passed")
        let settingsChecks = try await SettingsRegressionTests.run()
        print("Settings and safe exit: \(settingsChecks) checks passed")
        let sidebarChecks = try await SidebarOverlayScrollRegressionTests.run()
        print("Sidebar overlay scrolling: \(sidebarChecks) checks passed")
        let canvasPresentationChecks = try CanvasPresentationRegressionTests.run()
        print("Canvas presentation: \(canvasPresentationChecks) checks passed")
        let editorChecks = try await EditorMaterialRegressionTests.run()
        print("Editor materials: \(editorChecks) checks passed")
        let navigationChecks = try ProjectWindowNavigationRegressionTests.run()
        print("Window navigation: \(navigationChecks) checks passed")
        let filePanelChecks = try AppFilePanelsRegressionTests.run()
        print("Chinese file operations: \(filePanelChecks) checks passed")
    }
}
SWIFT

library_sources=("$library_project_root"/AoiStitcher/**/*.swift)
library_sources=("${(@)library_sources:#*/AoiStitcherApp.swift}")
# The unused Xcode SwiftData template requires a macro plug-in in standalone swiftc.
library_sources=("${(@)library_sources:#*/Item.swift}")
xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -enable-upcoming-feature DisableOutwardActorInference \
    -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature InferSendableFromCaptures \
    -enable-upcoming-feature MemberImportVisibility \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -target "$(uname -m)-apple-macos14.6" \
    "${library_sources[@]}" \
    "$library_project_root/Tests/ProjectLibraryRegressionTests.swift" \
    "$library_project_root/Tests/ProjectSourceLocationRegressionTests.swift" \
    "$library_project_root/Tests/ProjectHomeOrderingRegressionTests.swift" \
    "$library_project_root/Tests/ProjectMaterialGridRegressionTests.swift" \
    "$library_project_root/Tests/ProjectPhotoGroupInteractionTests.swift" \
    "$library_project_root/Tests/ProjectGroupBlankSelectionTests.swift" \
    "$library_project_root/Tests/ProjectGroupBlankDropTests.swift" \
    "$library_project_root/Tests/ProjectPhotoTransferRegressionTests.swift" \
    "$library_project_root/Tests/ProjectMaterialSelectionRegressionTests.swift" \
    "$library_project_root/Tests/ProjectPhotoGroupLayoutRegressionTests.swift" \
    "$library_project_root/Tests/ProjectThumbnailCacheRegressionTests.swift" \
    "$library_project_root/Tests/ProjectThumbnailRenderingRegressionTests.swift" \
    "$library_project_root/Tests/ProjectThumbnailScopeRegressionTests.swift" \
    "$library_project_root/Tests/PreferencesRegressionTests.swift" \
    "$library_project_root/Tests/SettingsRegressionTests.swift" \
    "$library_project_root/Tests/SettingsPresentationRegressionTests.swift" \
    "$library_project_root/Tests/AppValueControlsRegressionTests.swift" \
    "$library_project_root/Tests/GuideRegressionTests.swift" \
    "$library_project_root/Tests/SidebarOverlayScrollRegressionTests.swift" \
    "$library_project_root/Tests/CanvasPresentationRegressionTests.swift" \
    "$library_project_root/Tests/EditorMaterialRegressionTests.swift" \
    "$library_project_root/Tests/ProjectWindowNavigationRegressionTests.swift" \
    "$library_project_root/Tests/AppFilePanelsRegressionTests.swift" \
    "$library_test_dir/ProjectLibraryTestMain.swift" \
    -o "$library_test_dir/project-library-tests"
"$library_test_dir/project-library-tests"
