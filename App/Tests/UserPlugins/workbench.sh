#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-plugin-workbench.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir -p build/plugin-tests/workbench
for sample in palette class-bell; do
    HOME="$scratch" /usr/bin/python3 -I -B docs/plugins/v1/xtplugin.py pack "docs/plugins/v1/examples/$sample" --output-dir "$scratch" --install --wait 0 >/dev/null
done
source Scripts/build-config.sh
source Scripts/sources.sh
xtools_configure_build --min-macos 13.0
xtools_collect_all_sources --no-main
xcrun swiftc -whole-module-optimization -swift-version 5 -target "$XTOOLS_TARGET" -warnings-as-errors -parse-as-library \
    "${XTOOLS_SWIFT_COMPAT_FLAGS[@]}" "${XTOOLS_SOURCES[@]}" App/Tests/UserPlugins/{Services,Runtime,WebView}.swift \
    App/Tests/UserPlugins/Workbench/Verify.swift -o build/plugin-tests/workbench/check
build/plugin-tests/workbench/check "$scratch" "$PWD/build/plugin-tests/workbench"
