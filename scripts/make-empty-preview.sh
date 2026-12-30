#!/bin/zsh
# Create a separately signed local copy from a built AoiStitcher application.
set -euo pipefail
if (( $# != 2 )) || [[ ! -d "$1" || "$2" != *.app || -e "$2" || -L "$2" ]]; then
    print -u2 -- "请指定现有的 AoiStitcher.app 和一个未使用的体验版 .app 路径。"
    exit 2
fi
source_app="$1"
preview_app="$2"
source_info="$source_app/Contents/Info.plist"
build_number="$(plutil -extract CFBundleVersion raw -o - "$source_info")"
if [[ "$build_number" != <1-> || "$(plutil -extract CFBundleIdentifier raw -o - "$source_info")" != "polo-aoi.AoiStitcher" ]]; then
    print -u2 -- "无法确认 AoiStitcher 构建编号或应用标识。"
    exit 1
fi
if (( build_number < 14 )); then
    print -u2 -- "从 Build 14 开始支持独立空库体验。"
    exit 1
fi
ditto "$source_app" "$preview_app"
preview_info="$preview_app/Contents/Info.plist"
preview_id="polo-aoi.AoiStitcher.Preview"
if (( build_number == 14 )); then
    preview_id="$preview_id-b14"
fi
plutil -replace CFBundleIdentifier -string "$preview_id" "$preview_info"
plutil -replace CFBundleName -string "AoiStitcher 空库体验" "$preview_info"
plutil -replace CFBundleDisplayName -string "AoiStitcher 空库体验" "$preview_info"
codesign --force --sign - --timestamp=none "$preview_app"
codesign --verify --deep --strict --all-architectures "$preview_app"
print -r -- "本机体验版已创建，使用独立的项目、纸张与水印目录。"
