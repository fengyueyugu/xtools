#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build
xcrun swiftc -O -swift-version 5 -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Gestures/GestureBindings.swift Shortcuts/*.swift Shortcuts/Tests/Electron/main.swift -o build/check-electron-menus
build/check-electron-menus "$@"
