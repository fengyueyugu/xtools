#!/bin/bash
# Interactive macOS smoke test. Run with space for a menu bar icon.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
    App/Brand.swift App/GlassAppearance.swift App/MenuBar*.swift App/SystemMenuBarOverflow.swift \
    App/StatusItemController.swift App/StatusOverflowTab.swift App/Tests/StatusItem/main.swift \
    -o build/check-status-item
build/check-status-item
