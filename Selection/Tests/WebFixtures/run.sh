#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/xtools-selection-browser.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -warnings-as-errors Selection/SelectionCompatibility.swift Selection/Tests/WebFixtures/main.swift -o "$scratch/web-check"
"$scratch/web-check" "$scratch"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [[ -x "$chrome" ]]; then
    "$chrome" --headless --no-first-run --no-default-browser-check --disable-background-networking \
      --disable-extensions --disable-sync --user-data-dir="$scratch/profile" --dump-dom "file://$scratch/chrome.html" >"$scratch/result" 2>"$scratch/browser.log"
    grep -Fq 'data-verified="20"' "$scratch/result"
    echo 'Headless Google Chrome: 20/20 DOM selections on the local compatibility fixture (isolated profile)'
else
    echo 'Chrome fixture skipped: Google Chrome not installed'
fi
