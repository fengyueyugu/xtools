#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-group-profiles.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  Core/Compatibility/*.swift Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Gestures/GestureBindings.swift \
  Finder/Shared/FinderCommand.swift Finder/Shared/FinderActions.swift Finder/Shared/FinderMenuPreferences.swift \
  Shortcuts/HotKeyAvailability.swift Screenshots/*.swift \
  WindowGather/WindowGatherModel.swift WindowGather/WindowGatherGroups.swift WindowGather/WorkspaceTemplate.swift \
  App/Shell/ToolCommandHotKeys.swift App/Configuration/PortableConfiguration.swift App/MenuBar/MenuBarPreferences.swift \
  WindowGather/WindowGroupProfiles.swift WindowGather/Tests/Profiles/main.swift -o "$scratch/check"
"$scratch/check"
