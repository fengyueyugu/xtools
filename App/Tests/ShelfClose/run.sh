#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-shelf-close.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
    Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Screenshots/*.swift \
    App/ShelfStore.swift App/ShelfPanel.swift App/ShelfFileDrag.swift \
    App/Tests/ShelfClose/main.swift -o "$scratch/check"
"$scratch/check" "$scratch"
