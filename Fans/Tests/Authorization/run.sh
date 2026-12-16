#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/Fan Authorization Test.app"
mkdir -p "$app/Contents/MacOS"
cp App/Info.plist "$app/Contents/Info.plist"
Fans/build.sh "$app"
xcrun swiftc -O -parse-as-library -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos13.0" \
    Fans/FanController.swift Fans/FanReceipt.swift Fans/FanTemperature.swift Fans/FanServiceProtocol.swift \
    Fans/FanAuthorization.swift Fans/Tests/Authorization/check.swift -o "$app/Contents/MacOS/XTools"
bash Scripts/sign-code.sh --options runtime "$app"
python3 -B Fans/Tests/Authorization/package.py "$app"
"$app/Contents/MacOS/XTools"
plutil -replace XToolsFanInstallerSHA256 -string "$(printf '%064d' 0)" "$app/Contents/Info.plist"
"$app/Contents/MacOS/XTools" --invalid-metadata
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift Fans/*.swift Fans/Tests/AuthorizationView/main.swift -o "$tmp/ui"
"$tmp/ui"
bash Fans/Service/Tests/run.sh
python3 -B Fans/Tests/Installer/run.py
python3 -B Fans/Tests/Authorization/transport.py
