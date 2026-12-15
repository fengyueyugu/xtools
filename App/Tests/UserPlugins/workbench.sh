#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-plugin-workbench.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir -p build/plugin-tests/workbench
for sample in palette class-bell; do
    HOME="$scratch" /usr/bin/python3 -I -B docs/plugins/v1/xtplugin.py pack "docs/plugins/v1/examples/$sample" --output-dir "$scratch" --install --wait 0 >/dev/null
done
sources=()
for file in App/*.swift; do
    if [[ "$file" != App/main.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos14.0" -warnings-as-errors -parse-as-library \
    "${sources[@]}" Gestures/*.swift Finder/Shared/*.swift Finder/Host/*.swift Selection/*.swift Shortcuts/*.swift \
    Fans/*.swift Power/*.swift Screenshots/*.swift WindowGather/*.swift App/Tests/UserPlugins/{Services,Runtime,WebView}.swift \
    App/Tests/UserPlugins/Workbench/Verify.swift -o build/plugin-tests/workbench/check
build/plugin-tests/workbench/check "$scratch" "$PWD/build/plugin-tests/workbench"
