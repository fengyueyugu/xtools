#!/bin/bash
set -euo pipefail
selection_dir=$(cd "$(dirname "$0")/.." && pwd)
root_dir=$(cd "$selection_dir/.." && pwd)
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/xtools-selection.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT
cat "$selection_dir/SelectionCompatibility.swift" "$selection_dir/SelectionSettings.swift" "$selection_dir/SelectionPracticeView.swift" "$selection_dir/NativeSelectionCopy.swift" "$selection_dir/SelectionCopyController.swift" "$selection_dir/SelectionOverlayPanel.swift" "$selection_dir/Tests/Smoke.inc" "$selection_dir/Tests/Practice/main.swift" > "$fixture_dir/main.swift"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  "$root_dir/Core/Compatibility/AppKitCompatibility.swift" "$fixture_dir/main.swift" -o "$fixture_dir/check"
"$fixture_dir/check"
xcrun swiftc -swift-version 5 -warnings-as-errors "$selection_dir/NativeSelectionCopy.swift" "$selection_dir/Tests/Native/main.swift" -o "$fixture_dir/native"
"$fixture_dir/native"
/usr/bin/xcrun swift "$selection_dir/Tests/InstalledPaste/ClipboardGuard.swift" --check-restoration
