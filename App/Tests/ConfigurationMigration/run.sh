#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  CF-01|CF-02|CF-03|CF-04|CF-05|all) ;;
  *)
    echo "Unknown ConfigurationMigration test target: $target" >&2
    exit 2
    ;;
esac

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  "$root"/Core/Compatibility/*.swift "$root/Gestures/ShortcutChord.swift" \
  "$root/Gestures/ShortcutCaptureSession.swift" \
  "$root/Gestures/GestureBindings.swift" \
  "$root/Finder/Shared/FinderCommand.swift" \
  "$root/Finder/Shared/FinderActions.swift" \
  "$root/Finder/Shared/FinderMenuPreferences.swift" \
  "$root/Shortcuts/HotKeyAvailability.swift" \
  "$root/Screenshots"/*.swift \
  "$root/WindowGather/WindowGatherModel.swift" \
  "$root/WindowGather/WindowGatherGroups.swift" \
  "$root/WindowGather/WorkspaceTemplate.swift" \
  "$root/App/Shell/ToolCommandHotKeys.swift" \
  "$root/App/Configuration/PortableConfiguration.swift" \
  "$root/App/Configuration/ConfigurationMigrationPlan.swift" \
  "$root/App/Configuration/ConfigurationAdapters.swift" \
  "$root/App/Configuration/ConfigurationMigrationTransaction.swift" \
  "$root/App/Tests/ConfigurationMigration/main.swift" \
  -o "$root/build/check-config-migration"

"$root/build/check-config-migration" "$target"
