#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-upgrade.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/XTools Upgrade.app"
mkdir -p "$app/Contents/MacOS"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.xtools.source-upgrade</string>
<key>CFBundleName</key><string>XTools 升级助手</string>
<key>CFBundleExecutable</key><string>Upgrade</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
echo '正在从本地源码启动 XTools 升级助手…'
src=.
if [[ -f ../../App/Updates/SourceUpdate.swift && ! -f ./SourceUpdate.swift ]]; then src=../../App/Updates; fi
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
    "$src/UpdateReadiness.swift" "$src/OnlineUpdateController.swift" "$src/SourceUpdate.swift" Upgrade.swift \
    -o "$app/Contents/MacOS/Upgrade"
/usr/bin/codesign --force --sign - "$app"
"$app/Contents/MacOS/Upgrade" "$PWD/source_update.py"
