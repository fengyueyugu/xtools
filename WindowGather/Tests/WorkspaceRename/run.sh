#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-workspace-rename.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  App/MenuBar/MenuBarPreferences.swift WindowGather/WindowGatherModel.swift WindowGather/WindowGatherGroups.swift \
  WindowGather/WorkspaceTemplate.swift WindowGather/WorkspaceLayoutMapping.swift WindowGather/WorkspaceRestorePlan.swift \
  WindowGather/WorkspaceRename.swift WindowGather/Tests/WorkspaceRename/main.swift -o "$scratch/check"
"$scratch/check" "$scratch"
