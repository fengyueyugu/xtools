#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/xtools-undo.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/XTools Window Probe.app"
mkdir -p "$app/Contents/MacOS"
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.xtools.fixture.$(uuidgen)</string>
<key>CFBundleExecutable</key><string>Window</string>
<key>CFBundleName</key><string>Window Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library Scripts/ExperienceTests/Fixtures/Window.swift -o "$app/Contents/MacOS/Window"
codesign --force --sign - "$app"
bash Scripts/test-experience.sh --window-smoke "$app"
