#!/bin/zsh
set -euo pipefail
canvas_project_root="$(cd "$(dirname "$0")/.." && pwd)"
canvas_marketing_version="$(xcodebuild -project "$canvas_project_root/AoiStitcher.xcodeproj" \
    -scheme AoiStitcher -configuration Release -showBuildSettings 2>/dev/null \
    | awk -F ' = ' '$1 ~ /^[[:space:]]*MARKETING_VERSION$/ { print $2; exit }')"
if [[ -z "$canvas_marketing_version" ]]; then
    print -u2 -- "无法读取 App 版本号。"
    exit 1
fi
canvas_build_root="$(mktemp -d /tmp/aoistitcher-universal.XXXXXX)"
canvas_output_root="${1:-$canvas_project_root/../导出/AoiStitcher-$canvas_marketing_version}"
trap 'rm -rf "$canvas_build_root"' EXIT
# Xcode packages PublicAssets/BundledPapers. Keep personal papers out of builds.
xcodebuild -project "$canvas_project_root/AoiStitcher.xcodeproj" \
    -scheme AoiStitcher -configuration Release -derivedDataPath "$canvas_build_root" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO AD_HOC_CODE_SIGNING_ALLOWED=NO build
mkdir -p "$canvas_output_root"
if [[ -e "$canvas_output_root/AoiStitcher.app" ]]; then
    canvas_previous_root="$(mktemp -d "$canvas_output_root/previous-build.XXXXXX")"
    mv "$canvas_output_root/AoiStitcher.app" "$canvas_previous_root/AoiStitcher.app"
    print -r -- "保留上一份构建：$canvas_previous_root/AoiStitcher.app"
fi
ditto "$canvas_build_root/Build/Products/Release/AoiStitcher.app" "$canvas_output_root/AoiStitcher.app"
codesign --force --sign - "$canvas_output_root/AoiStitcher.app"
codesign --verify --strict "$canvas_output_root/AoiStitcher.app"
lipo -archs "$canvas_output_root/AoiStitcher.app/Contents/MacOS/AoiStitcher"
print -r -- "本地通用 App：$canvas_output_root/AoiStitcher.app"
