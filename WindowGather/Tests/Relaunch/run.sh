#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
mkdir -p build
xcrun swiftc -swift-version 5 -warnings-as-errors WindowGather/WindowGatherGroups.swift \
  WindowGather/Tests/Relaunch/main.swift -o build/check-group-relaunch
build/check-group-relaunch
