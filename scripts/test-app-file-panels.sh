#!/bin/zsh
set -euo pipefail
panel_project_root="$(cd "$(dirname "$0")/.." && pwd)"
panel_test_dir="$(mktemp -d /tmp/aoistitcher-file-panels.XXXXXX)"
trap 'rm -rf "$panel_test_dir"' EXIT

# Native panels are only configured and inspected; no interactive dialog opens.
cat > "$panel_test_dir/AppFilePanelTestMain.swift" <<'SWIFT'
import Foundation

@main struct AppFilePanelTestMain {
    @MainActor static func main() throws {
        let checks = try AppFilePanelsRegressionTests.run()
        print("Chinese file operations: \(checks) checks passed")
    }
}
SWIFT

xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -target "$(uname -m)-apple-macos14.6" \
    "$panel_project_root/AoiStitcher/AppFilePanels.swift" \
    "$panel_project_root/Tests/AppFilePanelsRegressionTests.swift" \
    "$panel_test_dir/AppFilePanelTestMain.swift" \
    -o "$panel_test_dir/file-panel-tests"
"$panel_test_dir/file-panel-tests"
