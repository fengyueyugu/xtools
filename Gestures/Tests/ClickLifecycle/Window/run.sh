#!/bin/bash
# Interactive smoke test; brings one short-lived fixture window to the foreground.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-click.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/Click Test.app"
mkdir -p "$bundle/Contents/MacOS"
cp App/Info.plist "$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.xtools.tests.recorder-click "$bundle/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Probe "$bundle/Contents/Info.plist"
plutil -replace CFBundleName -string 'XTools Click Test' "$bundle/Contents/Info.plist"
xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Core/Compatibility/*.swift Gestures/GestureBindings.swift App/Settings/GestureBindingsView.swift Screenshots/*.swift Shortcuts/*.swift Gestures/Tests/ClickLifecycle/Window/main.swift -o "$bundle/Contents/MacOS/Probe"
codesign --force --sign - "$bundle" 2>/dev/null
if [[ "${1:-}" == --offscreen-release ]]; then
    "$bundle/Contents/MacOS/Probe" --offscreen-release
    exit $?
fi
cp "$bundle/Contents/MacOS/Probe" "$scratch/activate"
touch "$scratch/result"
previous_pid=$("$scratch/activate" --front-pid)
open -n -W --env "XTOOLS_TEST_PREVIOUS_PID=$previous_pid" --stdout "$scratch/result" --stderr "$scratch/result" "$bundle" --args "$@" &
launcher=$!
"$scratch/activate" --activate "$bundle"
wait "$launcher"
cat "$scratch/result"
grep -Eq '^PASS SUITE:' "$scratch/result"
