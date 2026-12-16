#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/build-config.sh
source Scripts/sources.sh
xtools_configure_build --min-macos 13.0
mkdir -p build/feedback
xtools_collect_all_sources --no-main
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors -parse-as-library \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" "${XTOOLS_SOURCES[@]}" Scripts/FirstInstallTests/*.swift -o build/feedback/first-install
build/feedback/first-install "$@"
