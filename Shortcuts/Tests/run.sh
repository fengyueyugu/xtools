#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift Shortcuts/*.swift Shortcuts/Tests/main.swift -o build/shortcut-index-check
build/shortcut-index-check
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift Shortcuts/*.swift Shortcuts/Tests/ExtraSources/main.swift -o build/check-extra-shortcuts
build/check-extra-shortcuts
bash Shortcuts/Tests/Electron/run.sh
bash Shortcuts/Tests/Global/run.sh
bash Shortcuts/Tests/Scope/run.sh
