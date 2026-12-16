#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-group-migration.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
  Finder/Shared/FinderCommand.swift Finder/Shared/FinderActions.swift Finder/Shared/FinderMenuPreferences.swift \
  Shortcuts/HotKeyAvailability.swift Screenshots/*.swift \
  WindowGather/WindowGatherModel.swift WindowGather/WindowGatherGroups.swift WindowGather/WorkspaceTemplate.swift \
  App/Shell/ToolCommandHotKeys.swift App/Configuration/PortableConfiguration.swift App/Configuration/ConfigurationMigrationPlan.swift \
  App/Tests/GroupMigration/main.swift -o "$scratch/check"
"$scratch/check"
