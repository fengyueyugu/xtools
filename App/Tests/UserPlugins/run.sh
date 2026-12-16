#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-user-plugins.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
/usr/bin/python3 -B App/Tests/UserPlugins/sdk_test.py
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors -parse-as-library \
    App/Plugins/UserPlugin*.swift App/Plugins/PluginPrompt.swift App/Tests/UserPlugins/*.swift -o "$scratch/check"
"$scratch/check" "$scratch"
