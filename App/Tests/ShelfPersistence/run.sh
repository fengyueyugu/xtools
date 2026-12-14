#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/xtools-shelf-persistence.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
    Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
    Screenshots/*.swift App/ShelfStore.swift App/ShelfFileDrag.swift \
    App/Tests/ShelfPersistence/main.swift -o "$scratch/check"
"$scratch/check" "$scratch" seed
"$scratch/check" "$scratch" verify
