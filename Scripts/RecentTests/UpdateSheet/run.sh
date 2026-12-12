#!/bin/bash
# Requires a logged-in macOS session with Accessibility access for the test runner.
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/SheetFixture.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.dockerun.xtools.staging</string>
<key>CFBundleName</key><string>SheetFixture</string>
<key>CFBundleExecutable</key><string>SheetFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
xcrun swiftc -warnings-as-errors Scripts/RecentTests/UpdateSheet/main.swift -o "$app/Contents/MacOS/SheetFixture"
codesign --force --sign - "$app"
xcrun swiftc -warnings-as-errors Scripts/StopForUpdate.swift -o "$tmp/stop"
for kind in installing other; do
    message="正在安装 v0.2.11 并重新打开…"
    if [ "$kind" = other ]; then message="请先保存工作"; fi
    open -g -n -W "$app" --args "$tmp/$kind" "$message" &
    launch=$!
    for attempt in {1..40}; do
        if [ -f "$tmp/$kind" ]; then break; fi
        sleep 0.1
    done
    test "$(cat "$tmp/$kind")" = ready
    result=0
    "$tmp/stop" "$app" --online-version 0.2.11 || result=$?
    wait "$launch"
    echo "$kind exit=$result sheet=$(cat "$tmp/$kind")"
    if [ "$kind" = installing ]; then
        test "$result" = 0 && test "$(cat "$tmp/$kind")" = dismissed || exit 1
    else
        test "$result" = 1 && test "$(cat "$tmp/$kind")" = ready || exit 1
    fi
done
