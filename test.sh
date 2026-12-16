#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/build-config.sh
source Scripts/sources.sh
xtools_configure_build --min-macos 13.0
export CARGO_TARGET_DIR="$PWD/build/gesture-core-macos-${XTOOLS_MIN_MACOS}"
mkdir -p build
jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

if [[ "$XTOOLS_ENABLE_GESTURES" == "1" ]]; then
    "${CARGO:-cargo}" fmt --manifest-path Gestures/Core/Cargo.toml -- --check
    "${CARGO:-cargo}" test --locked --manifest-path Gestures/Core/Cargo.toml
    "${CARGO:-cargo}" clippy --all-targets --locked --manifest-path Gestures/Core/Cargo.toml -- -D warnings
else
    printf '跳过 Rust 手势核心检查：%s\n' "$XTOOLS_GESTURES_REASON"
fi

# 1. Compatibility matrix typecheck across simulated macOS 13–27 SDKs + feature toggles.
xtools_collect_all_sources
for sim_sdk in 13 14 15 26 27; do
    XTOOLS_SIMULATE_SDK_MAJOR="$sim_sdk" xtools_configure_build --min-macos 13.0
    xcrun swiftc -j "$jobs" -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors -typecheck \
        "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" "${XTOOLS_SOURCES[@]}"
done

# Verify disabled-feature compilation combinations cleanly typecheck.
xtools_configure_build --min-macos 13.0 --without-gestures --without-fans --without-finder
xcrun swiftc -j "$jobs" -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors -typecheck \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" "${XTOOLS_SOURCES[@]}"

# Restore default config for unit tests.
xtools_configure_build --min-macos 13.0

bash Core/Tests/Compatibility/run.sh

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift \
    App/MenuBar/MenuBar*.swift App/MenuBar/SystemMenuBarOverflow.swift \
    App/Tests/MenuBarExpansion/main.swift -o build/check-menu-bar-expansion
build/check-menu-bar-expansion

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    WindowGather/WindowGatherModel.swift WindowGather/WindowGatherGroups.swift WindowGather/Tests/main.swift -o build/check-window-gather
build/check-window-gather

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    Finder/Shared/*.swift Finder/Tests/main.swift -o build/check-finder
build/check-finder

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    Finder/Shared/*.swift Finder/Extension/FinderSync.swift Finder/Tests/Menu/main.swift -o build/check-finder-menu
build/check-finder-menu

bash Finder/Tests/bridge-smoke.sh

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    Core/Compatibility/*.swift Core/DesignSystem/GlassAppearance.swift \
    Finder/Shared/*.swift Finder/Host/*.swift Finder/Tests/Destinations/main.swift -o build/check-finder-destinations
build/check-finder-destinations

if [[ "$XTOOLS_ENABLE_GESTURES" == "1" ]]; then
    bash Gestures/Tests/run.sh
fi
bash Selection/Tests/run.sh

xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" \
    Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift \
    Screenshots/*.swift Screenshots/Tests/main.swift -o build/check-capture
build/check-capture

bash Scripts/test-version.sh
bash Shortcuts/Tests/run.sh
bash Fans/Tests/run.sh
bash Power/Tests/run.sh
bash Scripts/test-recent.sh
bash Selection/Tests/WebFixtures/run.sh
python3 Scripts/ResourceScenarios/test-thresholds.py
