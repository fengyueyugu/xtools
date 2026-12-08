#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 0 ]]; then
    app="$PWD/build/XTools.app"
elif [[ "$#" == 2 && "$1" == --from ]]; then
    app=$(cd "$2" && pwd -P)
else
    echo "用法：Scripts/install.sh [--from 已构建的XTools.app]" >&2
    exit 2
fi
[[ -x "$app/Contents/MacOS/XTools" ]] || { echo "请先运行 ./build.sh" >&2; exit 1; }
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" == local.xtools.app ]] || { echo "应用标识与 XTools 不符。" >&2; exit 1; }
codesign --verify --deep --strict "$app"
install_root="$HOME/Applications"
destination="$install_root/XTools.app"
mkdir -p "$install_root"
if [[ -e "$destination" ]]; then
    installed_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")
    [[ "$installed_id" == local.xtools.app ]] || { echo "安装路径已由其他应用使用。" >&2; exit 1; }
    python3 Scripts/signing-continuity.py --allow-adhoc-migration "$destination" "$app"
    bash Scripts/backup-update.sh "$destination" "$app" "$PWD/build/rollback"
    xcrun swift Scripts/StopForUpdate.swift "$destination"
fi
stage=$(mktemp -d "$install_root/.xtools-install.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/XTools.app"
codesign --verify --deep --strict "$stage/XTools.app"
if [[ -d "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
if ! mv "$stage/XTools.app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
pluginkit -a "$destination/Contents/PlugIns/XToolsFinder.appex"
/System/Library/CoreServices/pbs -update
open "$destination"
printf '已安装 %s\n' "$destination"
