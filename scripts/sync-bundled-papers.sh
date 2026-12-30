#!/bin/zsh
set -euo pipefail

# Explicit opt-in for a directory whose image rights and metadata were reviewed.
# Ordinary builds never run this script or read the user's editable paper library.
if (( $# != 1 )) || [[ ! -d "$1" ]]; then
    print -u2 -- "请明确指定已审核、可随软件发布的图片目录。"
    print -u2 -- '用法  zsh scripts/sync-bundled-papers.sh "/path/to/reviewed-papers"'
    exit 2
fi

paper_project_root="$(cd "$(dirname "$0")/.." && pwd -P)"
paper_source="$(cd "$1" && pwd -P)"
paper_destination="$paper_project_root/PublicAssets/BundledPapers"
if [[ "$paper_source" == / || "$paper_source" == "$paper_destination" ||
      "$paper_source" == "$paper_destination"/* || "$paper_destination" == "$paper_source"/* ]]; then
    print -u2 -- "来源和发布目录不能相同或互相嵌套。"
    exit 1
fi
if [[ -L "$paper_project_root/PublicAssets" || -L "$paper_destination" ]]; then
    print -u2 -- "发布目录不能是符号链接。"
    exit 1
fi
mkdir -p "$paper_destination"
if [[ -n "$(find "$paper_destination" -type l -print)" ]]; then
    print -u2 -- "发布目录含有符号链接，请先检查。"
    exit 1
fi

include_args=(--exclude='.*' --include='*/')
for extension in png jpg jpeg heic tif tiff bmp webp gif; do
    include_args+=(--include="*.${extension}" --include="*.${(U)extension}")
done
rsync -r --ignore-existing --prune-empty-dirs \
    "${include_args[@]}" --exclude='*' \
    "$paper_source/" "$paper_destination/"

paper_count="$(find "$paper_destination" -type f ! -name '.*' | wc -l | tr -d ' ')"
print -r -- "发布目录现有 $paper_count 个文件。已有同名文件已保留，请在提交前复核。"
