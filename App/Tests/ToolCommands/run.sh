#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  HK-01|HK-02|HK-03|HK-04|HK-05|all) ;;
  *)
    echo "Unknown ToolCommands test target: $target" >&2
    exit 2
    ;;
esac

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  "$root"/Core/Compatibility/*.swift "$root/Gestures/ShortcutChord.swift" \
  "$root/Gestures/ShortcutCaptureSession.swift" \
  "$root/Gestures/GestureBindings.swift" \
  "$root/App/Shell/ToolCommandDispatcher.swift" \
  "$root/App/Shell/ToolCommandHotKeys.swift" \
  "$root/App/Tests/ToolCommands/main.swift" \
  -o "$root/build/check-tool-commands"

"$root/build/check-tool-commands" "$target"
