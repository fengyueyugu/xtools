#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-shelf-close.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Screenshots/*.swift \
    App/Shelf/ShelfStore.swift App/Shelf/ShelfPanel.swift App/Shelf/ShelfFileDrag.swift \
    App/Tests/ShelfClose/main.swift -o "$scratch/check"
"$scratch/check" "$scratch"
