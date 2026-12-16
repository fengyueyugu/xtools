#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out="$PWD/build/screenshot-comparison"
mkdir -p "$out"
xcrun swiftc -O -swift-version 5 -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
    Screenshots/*.swift Screenshots/Tests/Comparison/main.swift -o "$out/compare"
"$out/compare" "$out/automated.csv" | tee "$out/summary.txt"
