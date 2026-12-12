#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build/experience
dir=Scripts/ResourceScenarios/Clipboard
xcrun clang -mmacosx-version-min=14.0 -O2 -Wall -Wextra -Werror -c "$dir/footprint.c" -o build/experience/footprint.o
xcrun swiftc -O -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos14.0" -parse-as-library \
    Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Screenshots/*.swift \
    "$dir/Test.swift" build/experience/footprint.o -o build/experience/copy-memory
build/experience/copy-memory
