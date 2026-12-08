#!/bin/bash
# Independent test volume. Only this script's own temporary disk image is mounted.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-transfer.XXXXXX")
volume="$scratch/mount"
mkdir "$volume"
mounted=0
cleanup() {
    if [[ $mounted == 1 ]]; then hdiutil detach "$volume" -quiet || { echo "测试卷仍挂载于 $volume" >&2; return 1; }; fi
    rm -rf "$scratch"
}
trap cleanup EXIT
hdiutil create -quiet -size 32m -fs HFS+ -volname "XToolsTransferTest" "$scratch/test.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$volume" "$scratch/test.dmg"
mounted=1
xcrun swiftc -swift-version 5 -warnings-as-errors Finder/Shared/*.swift Finder/Tests/main.swift -o "$scratch/check"
"$scratch/check" "$volume"
