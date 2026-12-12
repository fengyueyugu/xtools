#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
  Power/PowerSleepTypes.swift \
  Power/SleepBlockerScanner.swift \
  Power/DisplayBlackoutController.swift \
  Power/ClamshellLeaseController.swift \
  Power/PowerSleepController.swift \
  Power/Tests/main.swift \
  -o build/check-power
build/check-power
