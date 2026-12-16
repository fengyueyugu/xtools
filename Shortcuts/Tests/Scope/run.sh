#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/xtools-scope-tests.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
xcrun swiftc -O -swift-version 5 -warnings-as-errors \
  Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
  Shortcuts/*.swift Shortcuts/Tests/Scope/main.swift -o "$fixture/scope-check"
"$fixture/scope-check" "$fixture"
