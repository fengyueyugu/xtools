#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
XTOOLS_VERSION=$(Scripts/version.sh)
XTOOLS_BUILD_NUMBER=$(Scripts/version.sh --build)
XTOOLS_SOURCE=$(Scripts/version.sh --source)
printf '构建 XTools %s（%s），来源 %s\n' "$XTOOLS_VERSION" "$XTOOLS_BUILD_NUMBER" "$XTOOLS_SOURCE"
source Scripts/rust-env.sh
source Scripts/signing-env.sh
export MACOSX_DEPLOYMENT_TARGET=14.0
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
/usr/bin/plutil -insert XToolsSourceUpdates -bool YES "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$XTOOLS_VERSION" "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$XTOOLS_BUILD_NUMBER" "$app/Contents/Info.plist"
xcrun swiftc -parse-as-library -O Scripts/MakeIcon.swift -o "$stage/MakeIcon"
"$stage/MakeIcon" "$stage/AppIcon.iconset" App/Assets/Aperture.png
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
bash Gestures/build.sh "$app/Contents/Helpers"
bash Scripts/sign-code.sh "$app/Contents/Helpers/XToolsTouch"
bash Finder/build.sh "$app"
bash Fans/build.sh "$app"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
    App/*.swift Gestures/*.swift Finder/Shared/*.swift Finder/Host/*.swift Selection/*.swift Shortcuts/*.swift Fans/*.swift Power/*.swift Screenshots/*.swift WindowGather/*.swift \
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
