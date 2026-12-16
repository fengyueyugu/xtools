#!/bin/bash
# Optional live test. Uses only temporary apps. Pass --other-space to
# additionally check a background desktop on the main display.
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/relaunch-live.XXXXXX")
trap 'rm -r "$scratch"' EXIT
id="local.xtools.fixture.$(uuidgen)"
app="$scratch/Return.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleExecutable</key><string>Return</string>
<key>CFBundleName</key><string>Return</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
testdir=WindowGather/Tests/RelaunchLive
flags=(-swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors -parse-as-library)
xcrun swiftc "${flags[@]}" "$testdir/Window.swift" -o "$app/Contents/MacOS/Return"
peer="$scratch/Peer.app"
ditto "$app" "$peer"
plutil -replace CFBundleIdentifier -string "$id.peer" "$peer/Contents/Info.plist"
codesign --force --sign - "$peer"
codesign --force --sign - "$app"
source Scripts/build-config.sh
source Scripts/sources.sh
xtools_configure_build --min-macos 13.0
xtools_collect_all_sources --no-main
# A different executable name per run isolates the command-line app's defaults.
xcrun swiftc "${flags[@]}" -whole-module-optimization "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" "${XTOOLS_SOURCES[@]}" \
    "$testdir/main.swift" -o "$scratch/$id-check"
"$scratch/$id-check" "$app" "$@"
