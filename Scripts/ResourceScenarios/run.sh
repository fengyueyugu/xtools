#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source Scripts/rust-env.sh
temp=$(mktemp -d "${TMPDIR:-/tmp}/xtools-profile.XXXXXX")
trap 'rm -rf "$temp"' EXIT
bundle="$temp/XTools Profile.app"
mkdir -p "$bundle/Contents/"{MacOS,Helpers}
cp App/Info.plist "$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.xtools.performance.fixture "$bundle/Contents/Info.plist"
bash Gestures/build.sh "$bundle/Contents/Helpers"
bash Fans/build.sh "$bundle"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift Gestures/*.swift Shortcuts/*.swift Fans/*.swift \
    Scripts/ResourceScenarios/main.swift -o "$bundle/Contents/MacOS/XTools"
xcrun clang -O2 -fobjc-arc -Wall -Wextra -Werror Scripts/resource-snapshot.m -framework AppKit -o "$temp/snapshot"
python3 -B Scripts/ResourceScenarios/measure.py "$bundle" "$temp/snapshot" \
    "${XTOOLS_PROFILE_OUTPUT:-$PWD/build/performance/component-scenarios.json}" "$@"
