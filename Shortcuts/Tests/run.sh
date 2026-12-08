#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
xcrun swiftc -O -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/GestureBindings.swift Shortcuts/*.swift Shortcuts/Tests/main.swift -o build/shortcut-index-check
build/shortcut-index-check
