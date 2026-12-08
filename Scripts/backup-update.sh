#!/bin/bash
set -euo pipefail
old=$1
new=$2
archive_dir=$3
hash_of() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
previous_hash=$(hash_of "$old")
next_hash=$(hash_of "$new")
[[ -n "$previous_hash" && -n "$next_hash" ]] || { echo '无法读取应用签名，停止替换。' >&2; exit 1; }
[[ "$previous_hash" != "$next_hash" ]] || exit 0
mkdir -p "$archive_dir"
temp=$(mktemp -d "$archive_dir/.verify.XXXXXX")
trap 'rm -rf "$temp"' EXIT
zip="$archive_dir/XTools-$previous_hash.zip"
source_zip="$zip"
if [[ ! -f "$zip" ]]; then
    source_zip="$temp/old.zip"
    ditto -c -k --keepParent "$old" "$source_zip"
fi
ditto -x -k "$source_zip" "$temp/check"
restored="$temp/check/$(basename "$old")"
codesign --verify --deep --strict "$restored"
[[ "$(hash_of "$restored")" == "$previous_hash" ]] || { echo '备份签名与安装版不一致，停止替换。' >&2; exit 1; }
if [[ "$source_zip" != "$zip" ]]; then mv "$source_zip" "$zip"; fi
printf '已核验旧版签名备份 %s\n' "$zip"
