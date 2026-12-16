#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/build-config.sh
xtools_configure_build --min-macos 13.0
mkdir -p build
python3 -B Scripts/RecentTests/update_process.py
bash Scripts/RecentTests/UpdateChild/run.sh
xcrun swiftc -whole-module-optimization -parse-as-library -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors \
  "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
  Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift \
  App/MenuBar/MenuBar*.swift App/MenuBar/SystemMenuBarOverflow.swift \
  App/Shelf/ShelfStore.swift App/Updates/UpdateReadiness.swift \
  Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift Gestures/GestureActions.swift \
  Screenshots/*.swift Power/PowerSleepTypes.swift Power/SleepBlockerScanner.swift Power/DisplayBlackoutController.swift \
  Power/ClamshellLeaseController.swift Power/PowerSleepController.swift Scripts/RecentTests/*.swift -o build/check-recent
build/check-recent
