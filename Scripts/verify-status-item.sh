#!/bin/bash
# Interactive macOS smoke test. Run with space for a menu bar icon.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Core/Compatibility/*.swift Core/DesignSystem/Brand.swift Core/DesignSystem/GlassAppearance.swift App/MenuBar/MenuBar*.swift App/MenuBar/SystemMenuBarOverflow.swift \
    App/MenuBar/StatusItemController.swift App/MenuBar/StatusOverflowTab.swift App/Tests/StatusItem/main.swift \
    -o build/check-status-item
build/check-status-item
