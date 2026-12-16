#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'EOF'
用法：./build.sh [选项]

选项：
  --min-macos <版本>     设置最低支持 macOS 版本（默认 13.0，支持 13.0+）
  --with-gestures        强制构建触控板手势识别器（需要 Rust 1.85+）
  --without-gestures     禁用触控板手势模块（无需安装 Rust 即可构建）
  --with-fans            启用 SMC 风扇控制模块（默认）
  --without-fans         禁用 SMC 风扇控制模块
  --with-finder          启用 Finder 右键扩展模块（默认）
  --without-finder       禁用 Finder 右键扩展模块
  --strict               缺少可选工具链时报错退出，不自动降级
  --help, -h             显示此帮助信息

环境变量：
  XTOOLS_MIN_MACOS               同 --min-macos
  XTOOLS_SIMULATE_SDK_MAJOR      模拟低版本 SDK 宏用于兼容性测试（13/14/15/26/27）
EOF
    exit 0
fi

XTOOLS_VERSION=$(Scripts/version.sh)
XTOOLS_BUILD_NUMBER=$(Scripts/version.sh --build)
XTOOLS_SOURCE=$(Scripts/version.sh --source)
printf '构建 XTools %s（%s），来源 %s\n' "$XTOOLS_VERSION" "$XTOOLS_BUILD_NUMBER" "$XTOOLS_SOURCE"

source Scripts/build-config.sh
source Scripts/sources.sh
xtools_configure_build "$@"
if (( ${#XTOOLS_REMAINING_ARGS[@]} > 0 )); then
    printf '未知参数：%s\n' "${XTOOLS_REMAINING_ARGS[*]}" >&2
    exit 2
fi
xtools_print_build_plan

source Scripts/signing-env.sh

mkdir -p build
stage=$(mktemp -d "$PWD/build/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/XTools.app"
mkdir -p "$app/Contents/"{MacOS,Helpers,Resources}
cp App/Info.plist "$app/Contents/Info.plist"
cp App/Assets/CaptureStudy.jpg "$app/Contents/Resources/CaptureStudy.jpg"
export XTOOLS_VERSION XTOOLS_BUILD_NUMBER
cp Scripts/SourceUpdate/source_update.py "$app/Contents/Resources/"
kit="$app/Contents/Resources/PluginKit"
mkdir -p "$kit/examples/palette" "$kit/examples/class-bell"
cp docs/plugins/v1/{README.md,xtplugin.py} "$kit/"
cp docs/plugins/v1/examples/palette/{manifest.json,index.html,app.js,style.css} "$kit/examples/palette/"
cp docs/plugins/v1/examples/class-bell/{manifest.json,index.html,app.js,style.css} "$kit/examples/class-bell/"

/usr/bin/plutil -insert XToolsBuildSource -string "$XTOOLS_SOURCE" "$app/Contents/Info.plist"
/usr/bin/plutil -insert XToolsBuildSDK -string "$XTOOLS_SDK_VERSION" "$app/Contents/Info.plist"
/usr/bin/plutil -insert XToolsSourceUpdates -bool YES "$app/Contents/Info.plist"
/usr/bin/plutil -replace LSMinimumSystemVersion -string "$XTOOLS_MIN_MACOS" "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$XTOOLS_VERSION" "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$XTOOLS_BUILD_NUMBER" "$app/Contents/Info.plist"

xcrun swiftc -parse-as-library -O Scripts/MakeIcon.swift -o "$stage/MakeIcon"
"$stage/MakeIcon" "$stage/AppIcon.iconset" App/Assets/Aperture.png
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

if [[ "$XTOOLS_ENABLE_GESTURES" == "1" ]]; then
    bash Gestures/build.sh "$app/Contents/Helpers"
    bash Scripts/sign-code.sh "$app/Contents/Helpers/XToolsTouch"
fi
if [[ "$XTOOLS_ENABLE_FINDER" == "1" ]]; then
    bash Finder/build.sh "$app"
fi
if [[ "$XTOOLS_ENABLE_FANS" == "1" ]]; then
    bash Fans/build.sh "$app"
fi

xtools_collect_all_sources
jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
xcrun swiftc -j "$jobs" -O -swift-version 5 -target "$XTOOLS_TARGET" \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    "${XTOOLS_SOURCES[@]}" \
    -o "$app/Contents/MacOS/XTools"

bash Scripts/sign-code.sh --options runtime "$app"
codesign --verify --deep --strict "$app"

archive="$PWD/build/XTools.zip"
[[ ! -d "$archive" ]] || { echo "目录占用了构建产物路径 $archive" >&2; exit 1; }
ditto -c -k --keepParent "$app" "$stage/XTools.zip"
mv -f "$stage/XTools.zip" "$archive"

# Retire the unpacked build product used before builds were archived.
legacy="$PWD/build/XTools.app"
if [[ -d "$legacy" && ! -L "$legacy" ]]; then
    legacy_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$legacy/Contents/Info.plist" 2>/dev/null || true)
    case "$legacy_id" in
      com.dockerun.xtools|com.dockerun.xtools.staging|com.dockerun.xtools.dev|local.xtools.app)
        mv "$legacy" "$stage/previous.bundle" ;;
    esac
fi
printf '已构建 %s\n' "$archive"
