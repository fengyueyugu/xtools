#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-compat-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

# 1. Verify Scripts/build-config.sh matrix logic & auto-degradation
bash -c '
set -euo pipefail
source Scripts/build-config.sh

# Simulated SDK 13 + clamping of < 13.0 min-macos
XTOOLS_SIMULATE_SDK_MAJOR=13 xtools_configure_build --min-macos 12.0 2>/dev/null
[[ "$XTOOLS_MIN_MACOS" == "13.0" ]]
[[ "$XTOOLS_SDK_MAJOR" == "13" ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " == *" XTOOLS_SDK_EXPLICIT "* ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " != *" XTOOLS_SDK_MACOS_14 "* ]]

# Simulated SDK 14 clamping when min-macos > SDK
XTOOLS_SIMULATE_SDK_MAJOR=14 xtools_configure_build --min-macos 15.0 2>/dev/null
[[ "$XTOOLS_MIN_MACOS" == "14.0" ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " == *" XTOOLS_SDK_MACOS_14 "* ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " != *" XTOOLS_SDK_MACOS_15 "* ]]

# Explicit feature pruning
xtools_configure_build --min-macos 13.0 --without-gestures --without-fans --without-finder
[[ "$XTOOLS_ENABLE_GESTURES" == "0" && "$XTOOLS_ENABLE_FANS" == "0" && "$XTOOLS_ENABLE_FINDER" == "0" ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " == *" XTOOLS_DISABLE_GESTURES "* ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " == *" XTOOLS_DISABLE_FANS "* ]]
[[ " ${XTOOLS_SWIFT_COMPAT_FLAGS[*]} " == *" XTOOLS_DISABLE_FINDER "* ]]

# Missing Rust auto-degrades in default mode, fails in --strict mode
CARGO=/nonexistent/cargo xtools_configure_build --min-macos 13.0
[[ "$XTOOLS_ENABLE_GESTURES" == "0" ]]
if CARGO=/nonexistent/cargo xtools_configure_build --min-macos 13.0 --strict 2>/dev/null; then
    echo "FAIL: --strict must reject missing Rust" >&2
    exit 1
fi
echo "PASS: build-config.sh SDK detection, clamping, pruning, and Rust auto-degradation"
'

# 2. Compile and run Swift compatibility checks under simulated SDK 13 (degraded) and default SDK
source Scripts/build-config.sh
XTOOLS_SIMULATE_SDK_MAJOR=13 xtools_configure_build --min-macos 13.0 --without-gestures --without-fans --without-finder
xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" Core/Compatibility/*.swift Core/Tests/Compatibility/main.swift \
    -o "$scratch/compat-sdk13-pruned"
"$scratch/compat-sdk13-pruned"

xtools_configure_build --min-macos 13.0
xcrun swiftc -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" Core/Compatibility/*.swift Core/Tests/Compatibility/main.swift \
    -o "$scratch/compat-default"
"$scratch/compat-default"
