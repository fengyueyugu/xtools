#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  WS-01|WS-02|WS-03|WS-04|WS-05|all) ;;
  *)
    echo "Unknown workspace test target: $target" >&2
    exit 2
    ;;
esac

sources=(
  "$root/App/MenuBar/MenuBarPreferences.swift"
  "$root/WindowGather/WindowGatherModel.swift"
  "$root/WindowGather/WindowGatherGroups.swift"
  "$root/WindowGather/WorkspaceTemplate.swift"
)
if [[ -f "$root/WindowGather/WorkspaceLayoutMapping.swift" ]]; then
  sources+=("$root/WindowGather/WorkspaceLayoutMapping.swift")
fi
if [[ -f "$root/WindowGather/WorkspaceRestorePlan.swift" ]]; then
  sources+=("$root/WindowGather/WorkspaceRestorePlan.swift")
fi

xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
  "${sources[@]}" \
  "$root/WindowGather/Tests/Workspaces/main.swift" \
  -o "$root/build/check-workspaces"

"$root/build/check-workspaces" "$target"
