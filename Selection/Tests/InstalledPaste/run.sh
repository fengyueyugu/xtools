#!/bin/bash
# Opt-in desktop test. All input is directed to verified fixture or XTools PIDs.
set -euo pipefail
cd "$(dirname "$0")"
root=$(mktemp -d "${TMPDIR:-/tmp}/xtools-installed-paste.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors Editor.swift -o "$root/Editor"
app="$root/sink.app"
mkdir -p "$app/Contents/MacOS"
mv "$root/Editor" "$app/Contents/MacOS/Editor"
/usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string local.xtools.tests.browserpaste.sink "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleExecutable -string Editor "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app" 2>/dev/null
cp Browser.py "$root/Browser.py"
/usr/bin/xcrun swift - "$root" "$@" < ClipboardGuard.swift
