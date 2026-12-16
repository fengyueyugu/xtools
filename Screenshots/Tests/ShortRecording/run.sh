#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  RV-01|RV-02|RV-03|RV-04|RV-05|all) ;;
  *)
    echo "Unknown ShortRecording test target: $target" >&2
    exit 2
    ;;
esac

if [[ "$target" == "RV-02" || "$target" == "all" ]]; then
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    "$root/Screenshots/ShortRecordingWriter.swift" \
    "$root/Screenshots/Tests/ShortRecording/Writer/main.swift" \
    -o "$root/build/check-short-recording-writer"
  "$root/build/check-short-recording-writer"
fi

if [[ "$target" != "RV-02" ]]; then
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    "$root/Core/Compatibility"/*.swift \
    "$root/Gestures/ShortcutChord.swift" \
    "$root/Gestures/ShortcutCaptureSession.swift" \
    "$root/Screenshots"/*.swift \
    "$root/Screenshots/Tests/ShortRecording/main.swift" \
    -o "$root/build/check-short-recording"
  "$root/build/check-short-recording" "$target"
fi
