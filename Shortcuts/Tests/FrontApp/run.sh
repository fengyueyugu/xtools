#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  QS-01|QS-02|QS-03|QS-04|all) ;;
  *)
    echo "Unknown FrontApp shortcut test target: $target" >&2
    exit 2
    ;;
esac

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  "$root/Core/Compatibility"/*.swift \
  "$root/Core/DesignSystem/GlassAppearance.swift" \
  "$root/Gestures/ShortcutChord.swift" \
  "$root/Gestures/ShortcutCaptureSession.swift" \
  "$root/Gestures/GestureBindings.swift" \
  "$root/Shortcuts"/*.swift \
  "$root/Shortcuts/Tests/FrontApp/main.swift" \
  -o "$root/build/check-front-app-shortcuts"

"$root/build/check-front-app-shortcuts" "$target"
