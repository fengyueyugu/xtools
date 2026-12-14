#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-reconnect.XXXXXX")
trap 'if [[ -f "$scratch/check" ]]; then unlink "$scratch/check"; fi; rmdir "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors WindowGather/WindowGatherGroups.swift \
    WindowGather/Tests/Reconnect/main.swift -o "$scratch/check"
"$scratch/check"
