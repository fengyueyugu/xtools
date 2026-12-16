#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
flags=(-O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors -parse-as-library)
xcrun swiftc "${flags[@]}" ../FanServiceProtocol.swift FanService.swift Tests/ServiceTests.swift -o "$temp/verify"
codesign --force --sign - --options runtime "$temp/verify"
hash=$(codesign -dvvv "$temp/verify" 2>&1 | sed -n 's/^CDHash=//p')
"$temp/verify" "$hash"
xcrun swiftc "${flags[@]}" ../FanServiceProtocol.swift ./*.swift -o "$temp/daemon"
status=0
"$temp/daemon" "$(id -u)" "$hash" remembered || status=$?
[[ $status -eq 77 ]] || { echo "Expected EX_NOPERM from an unprivileged launch, got $status" >&2; exit 1; }
