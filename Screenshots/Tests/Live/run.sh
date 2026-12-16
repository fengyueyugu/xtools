#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-capture-live.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors Core/Compatibility/*.swift Screenshots/CaptureMarkup.swift Screenshots/CaptureGlyph.swift Screenshots/AreaCaptureEditor.swift Screenshots/AreaCaptureCanvas.swift \
  Screenshots/Tests/Live/main.swift -o "$scratch/check"
"$scratch/check" "$@"
