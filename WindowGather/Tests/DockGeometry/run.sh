#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-dock-geometry.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors WindowGather/WindowGatherModel.swift \
    App/MenuBar/MenuBarPreferences.swift WindowGather/WindowGatherGroups.swift WindowGather/WindowGatherStage.swift WindowGather/WindowDockGeometry.swift WindowGather/Tests/DockGeometry/main.swift -o "$scratch/check"
"$scratch/check"
