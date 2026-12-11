#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  SH-01|SH-02|SH-03|SH-04|all) ;;
  *)
    echo "Unknown Shelf test target: $target" >&2
    exit 2
    ;;
esac

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
  "$root/Gestures/ShortcutChord.swift" \
  "$root/Gestures/ShortcutCaptureSession.swift" \
  "$root/Finder/Shared/FinderCommand.swift" \
  "$root/Finder/Shared/FinderActions.swift" \
  "$root/Finder/Shared/FinderRequest.swift" \
  "$root/Finder/Shared/FinderMenuPreferences.swift" \
  "$root/Screenshots"/*.swift \
  "$root/App/ShelfStore.swift" \
  "$root/App/ShelfFileDrag.swift" \
  "$root/App/Tests/Shelf/main.swift" \
  -o "$root/build/check-shelf"

"$root/build/check-shelf" "$target"
