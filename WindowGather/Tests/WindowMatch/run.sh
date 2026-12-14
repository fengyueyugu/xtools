#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-window-match.XXXXXX")
trap 'if [[ -f "$scratch/check" ]]; then unlink "$scratch/check"; fi; rmdir "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors \
    Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
    Finder/Shared/FinderCommand.swift Finder/Shared/FinderActions.swift Finder/Shared/FinderMenuPreferences.swift \
    Shortcuts/HotKeyAvailability.swift Screenshots/*.swift App/MenuBarPreferences.swift \
    WindowGather/{WindowGatherModel,WindowGatherGroups,WorkspaceTemplate,WindowGatherSpaceManager,WorkspaceLayoutMapping,WindowGroupMigration}.swift \
    App/ToolCommandHotKeys.swift App/PortableConfiguration.swift WindowGather/Tests/WindowMatch/main.swift -o "$scratch/check"
"$scratch/check"
