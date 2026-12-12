#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/rust-env.sh
export CARGO_TARGET_DIR="$PWD/build/gesture-core"
mkdir -p build
"${CARGO:-cargo}" fmt --manifest-path Gestures/Core/Cargo.toml -- --check
"${CARGO:-cargo}" test --locked --manifest-path Gestures/Core/Cargo.toml
"${CARGO:-cargo}" clippy --all-targets --locked --manifest-path Gestures/Core/Cargo.toml -- -D warnings
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors -typecheck \
    App/*.swift Gestures/*.swift Finder/Shared/*.swift Finder/Host/*.swift Selection/*.swift Shortcuts/*.swift Fans/*.swift Power/*.swift Screenshots/*.swift WindowGather/*.swift
xcrun swiftc -swift-version 5 -warnings-as-errors App/GlassAppearance.swift App/MenuBar*.swift App/SystemMenuBarOverflow.swift \
    App/Tests/MenuBarExpansion/main.swift -o build/check-menu-bar-expansion
build/check-menu-bar-expansion
xcrun swiftc -swift-version 5 -warnings-as-errors WindowGather/WindowGatherModel.swift WindowGather/WindowGatherGroups.swift WindowGather/Tests/main.swift -o build/check-window-gather
build/check-window-gather
xcrun swiftc -swift-version 5 -warnings-as-errors Finder/Shared/*.swift Finder/Tests/main.swift -o build/check-finder
build/check-finder
xcrun swiftc -swift-version 5 -warnings-as-errors Finder/Shared/*.swift Finder/Extension/FinderSync.swift Finder/Tests/Menu/main.swift -o build/check-finder-menu
build/check-finder-menu
bash Finder/Tests/bridge-smoke.sh
xcrun swiftc -swift-version 5 -warnings-as-errors App/GlassAppearance.swift Finder/Shared/*.swift Finder/Host/*.swift Finder/Tests/Destinations/main.swift -o build/check-finder-destinations
build/check-finder-destinations
bash Gestures/Tests/run.sh
bash Selection/Tests/run.sh
xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Screenshots/*.swift Screenshots/Tests/main.swift -o build/check-capture
build/check-capture
bash Scripts/test-version.sh
bash Shortcuts/Tests/run.sh
bash Fans/Tests/run.sh
bash Power/Tests/run.sh
bash Scripts/test-recent.sh

bash Selection/Tests/WebFixtures/run.sh
python3 Scripts/ResourceScenarios/test-thresholds.py
