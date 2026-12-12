#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/feedback
sources=()
for file in App/*.swift; do
    if [[ "$file" != App/main.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors -parse-as-library \
    "${sources[@]}" Gestures/*.swift Finder/Shared/*.swift Finder/Host/*.swift Selection/*.swift Shortcuts/*.swift \
    Fans/*.swift Power/*.swift Screenshots/*.swift WindowGather/*.swift Scripts/FirstInstallTests/*.swift -o build/feedback/first-install
build/feedback/first-install "$@"
