#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" == 0 ]]; then
    source_path="$PWD/build/XTools.zip"
    if [[ ! -f "$source_path" ]]; then source_path="$PWD/build/XTools.app"; fi
elif [[ "$#" == 2 && "$1" == --from ]]; then
    source_path="$2"
    if [[ "$source_path" != /* ]]; then source_path="$PWD/$source_path"; fi
else
    echo "用法为 Scripts/install.sh [--from XTools.zip 或 XTools.app 的路径]" >&2
    exit 2
fi
[[ -d "$source_path" || ( -f "$source_path" && "$source_path" == *.zip ) ]] ||
    { echo "找不到构建产物，请先运行 ./build.sh" >&2; exit 1; }

install_root="$HOME/Applications"
destination="$install_root/XTools.app"
mkdir -p "$install_root"
exec 9>>"$install_root/.xtools-install.lock"
/usr/bin/lockf -t 30 9

stage=$(mktemp -d "$install_root/.xtools-install.XXXXXX")
cleanup() {
    if [[ -d "$stage/previous.bundle" && ! -e "$destination" && ! -L "$destination" ]]; then
        if ! mv "$stage/previous.bundle" "$destination"; then
            printf '恢复失败，旧版保存在 %s\n' "$stage/previous.bundle" >&2
            return 1
        fi
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

incoming="$stage/incoming"
app="$incoming/XTools.app"
mkdir "$incoming"
if [[ -d "$source_path" ]]; then
    ditto "$source_path" "$app"
else
    ditto -x -k "$source_path" "$incoming"
fi
[[ ! -L "$app" ]] || { echo "安装包内的应用必须是实际目录。" >&2; exit 1; }
[[ -x "$app/Contents/MacOS/XTools" ]] || { echo "请先运行 ./build.sh" >&2; exit 1; }
app_bid=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
case "$app_bid" in
  com.dockerun.xtools|com.dockerun.xtools.staging|com.dockerun.xtools.dev|local.xtools.app) ;;
  *) echo "应用标识与 XTools 不符：$app_bid" >&2; exit 1 ;;
esac
codesign --verify --deep --strict "$app"
[[ ! -L "$destination" ]] || { echo "安装路径指向符号链接，请检查该路径。" >&2; exit 1; }
if [[ -e "$destination" ]]; then
    installed_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")
    case "$installed_id" in
      com.dockerun.xtools|com.dockerun.xtools.staging|com.dockerun.xtools.dev|local.xtools.app) ;;
      *) echo "安装路径已由其他应用使用：$installed_id" >&2; exit 1 ;;
    esac
    python3 Scripts/signing-continuity.py --allow-adhoc-migration "$destination" "$app"
    bash Scripts/backup-update.sh "$destination" "$app" "$PWD/build/rollback"
    xcrun swift Scripts/StopForUpdate.swift "$destination"
    mv "$destination" "$stage/previous.bundle"
fi
mv "$app" "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
pluginkit -a "$destination/Contents/PlugIns/XToolsFinder.appex"
/System/Library/CoreServices/pbs -update
open "$destination"
printf '已安装 %s\n' "$destination"
