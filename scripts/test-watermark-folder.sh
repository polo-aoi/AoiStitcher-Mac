#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/aoistitcher-watermark-tests.XXXXXX)"
trap 'rm -rf "$work"' EXIT
sources=(AoiStitcher/**/*.swift)
sources=("${(@)sources:#*/AoiStitcherApp.swift}")
xcrun swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -target "$(uname -m)-apple-macos14.6" "${sources[@]}" \
    Tests/WatermarkFolderRegressionTests.swift -o "$work/run"
"$work/run"
