#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-pointer-shake.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors -O \
    Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
    WindowGather/WindowShakeGesture.swift App/Shell/PointerShakeMenu.swift \
    App/Tests/PointerShakeMenu/main.swift -o "$scratch/check"
"$scratch/check"
