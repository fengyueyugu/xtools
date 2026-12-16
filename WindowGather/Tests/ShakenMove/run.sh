#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-shaken-move.XXXXXX")
trap 'if [[ -f "$scratch/check" ]]; then unlink "$scratch/check"; fi; rmdir "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors App/MenuBar/MenuBarPreferences.swift \
    WindowGather/WindowGather{Model,Groups,Placement,SpaceManager,Stage}.swift \
    WindowGather/WindowDockGeometry.swift WindowGather/WorkspaceUndo.swift \
    WindowGather/Tests/ShakenMove/main.swift -o "$scratch/check"
"$scratch/check"
