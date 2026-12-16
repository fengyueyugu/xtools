#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build
sources=()
for file in Shortcuts/*.swift; do
    if [[ "$file" != Shortcuts/ShortcutInspectorView.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -O -swift-version 5 -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift "${sources[@]}" Shortcuts/Tests/Global/main.swift -o build/shortcut-global-check
build/shortcut-global-check
