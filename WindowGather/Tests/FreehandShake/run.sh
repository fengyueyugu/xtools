#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-freehand.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors WindowGather/WindowShakeGesture.swift \
    WindowGather/Tests/FreehandShake/main.swift -o "$scratch/check"
"$scratch/check"
