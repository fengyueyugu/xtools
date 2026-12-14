#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-selection-intent.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cat SelectionCompatibility.swift SelectionSettings.swift SelectionPracticeView.swift \
    NativeSelectionCopy.swift SelectionCopyController.swift Tests/Intent/main.inc > "$scratch/main.swift"
xcrun swiftc -swift-version 5 -warnings-as-errors "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
