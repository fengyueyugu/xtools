#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/ChildFixture.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.dockerun.xtools.staging</string>
<key>CFBundleName</key><string>ChildFixture</string>
<key>CFBundleExecutable</key><string>ChildFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
xcrun swiftc -warnings-as-errors Scripts/RecentTests/UpdateChild/main.swift -o "$app/Contents/MacOS/ChildFixture"
codesign --force --sign - "$app"
open -n -g -W "$app" --args "$tmp" "$PWD/Scripts/StopForUpdate.swift"
for attempt in {1..90}; do
    if [[ -s "$tmp/result" ]]; then break; fi
    sleep 0.1
done
cat "$tmp/stop.log"
echo "Parent $(cat "$tmp/reply") the quit request, installer exit $(cat "$tmp/result")"
test "$(cat "$tmp/reply")" = approved
test "$(cat "$tmp/result")" = 0
