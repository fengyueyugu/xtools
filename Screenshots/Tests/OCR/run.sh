#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  OC-01|OC-02|OC-03|OC-04|all) ;;
  *)
    echo "Unknown OCR test target: $target" >&2
    exit 2
    ;;
esac

if [[ "$target" == "OC-02" || "$target" == "all" ]]; then
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    "$root/Core/Compatibility"/*.swift \
    "$root/Gestures/ShortcutChord.swift" \
    "$root/Gestures/ShortcutCaptureSession.swift" \
    "$root/Screenshots"/*.swift \
    "$root/Screenshots/Tests/OCR/RegionSelection/main.swift" \
    -o "$root/build/check-ocr-region"
  "$root/build/check-ocr-region"
fi

if [[ "$target" != "OC-02" ]]; then
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    "$root/Core/Compatibility"/*.swift \
    "$root/Gestures/ShortcutChord.swift" \
    "$root/Gestures/ShortcutCaptureSession.swift" \
    "$root/Screenshots"/*.swift \
    "$root/Screenshots/Tests/OCR/main.swift" \
    -o "$root/build/check-ocr"
  "$root/build/check-ocr" "$target"
fi
