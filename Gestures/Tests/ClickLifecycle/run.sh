#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build
xcrun swiftc -swift-version 5 -warnings-as-errors \
  Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
  Gestures/Tests/ClickLifecycle/main.swift -o build/check-tap-startup
build/check-tap-startup
