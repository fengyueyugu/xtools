#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/xtools-shelf-persistence.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
    Screenshots/*.swift App/Shelf/ShelfStore.swift App/Shelf/ShelfFileDrag.swift \
    App/Tests/ShelfPersistence/main.swift -o "$scratch/check"
"$scratch/check" "$scratch" seed
"$scratch/check" "$scratch" verify
