#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
python3 -B Scripts/RecentTests/update_process.py
bash Scripts/RecentTests/UpdateChild/run.sh
xcrun swiftc -whole-module-optimization -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
  App/GlassAppearance.swift App/MenuBar*.swift App/SystemMenuBarOverflow.swift App/ShelfStore.swift App/UpdateReadiness.swift \
  Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift Gestures/GestureActions.swift \
  Screenshots/*.swift Power/PowerSleepTypes.swift Power/SleepBlockerScanner.swift Power/DisplayBlackoutController.swift \
  Power/ClamshellLeaseController.swift Power/PowerSleepController.swift Scripts/RecentTests/*.swift -o build/check-recent
build/check-recent
