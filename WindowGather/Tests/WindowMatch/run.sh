#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-window-match.XXXXXX")
trap 'if [[ -f "$scratch/check" ]]; then unlink "$scratch/check"; fi; rmdir "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
    Finder/Shared/FinderCommand.swift Finder/Shared/FinderActions.swift Finder/Shared/FinderMenuPreferences.swift \
    Shortcuts/HotKeyAvailability.swift Screenshots/*.swift App/MenuBar/MenuBarPreferences.swift \
    WindowGather/{WindowGatherModel,WindowGatherGroups,WorkspaceTemplate,WindowGatherSpaceManager,WorkspaceLayoutMapping,WindowGroupMigration}.swift \
    App/Shell/ToolCommandHotKeys.swift App/Configuration/PortableConfiguration.swift WindowGather/Tests/WindowMatch/main.swift -o "$scratch/check"
"$scratch/check"
