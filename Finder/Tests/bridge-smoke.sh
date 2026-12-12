#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
fixture=$(mktemp -d)
suite="local.xtools.bridgeqa.menu.$(uuidgen)"
trap 'defaults delete "$suite" >/dev/null 2>&1 || true; rm -rf "$fixture"' EXIT
receiver="$fixture/Receiver.app"
trusted="$receiver/Contents/PlugIns/Trusted.app"
mkdir -p "$trusted/Contents/MacOS" "$receiver/Contents/MacOS"
python3 - "$receiver" "$trusted" "$suite" "$fixture/entitlements.plist" <<'PY'
import plistlib, sys, uuid
from pathlib import Path
run = uuid.uuid4().hex
for path, role in ((Path(sys.argv[1]), "receiver"), (Path(sys.argv[2]), "trusted")):
    info = dict(CFBundleIdentifier=f"local.xtools.bridgeqa.{role}.{run}", CFBundleExecutable="Test", CFBundlePackageType="APPL", LSUIElement=True)
    info["XToolsFixturePreferences"] = sys.argv[3]
    if role == "receiver":
        info["CFBundleURLTypes"] = [{"CFBundleURLSchemes": ["xtools-bridge-qa"]}]
    (path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
entitlements = plistlib.loads(Path("Finder/Extension/Entitlements.plist").read_bytes())
key = "com.apple.security.temporary-exception.shared-preference.read-only"
assert entitlements[key] == ["local.xtools.findermenu"]
entitlements[key] = [sys.argv[3]]
Path(sys.argv[4]).write_bytes(plistlib.dumps(entitlements))
PY
defaults write "$suite" disabledCommands -array newText
xcrun swiftc -target "$(uname -m)-apple-macos14.0" -O -parse-as-library -swift-version 5 -warnings-as-errors Finder/Shared/*.swift Finder/Tests/BridgeHarness.swift -o "$trusted/Contents/MacOS/Test"
cp "$trusted/Contents/MacOS/Test" "$receiver/Contents/MacOS/Test"
codesign -s - -f --options runtime --entitlements "$fixture/entitlements.plist" "$trusted"
codesign -s - -f "$receiver"
check() {
    rm -f "$fixture/receipt"
    "$1/Contents/MacOS/Test" "$fixture" "$2"
    for _ in {1..60}; do
        [[ -f "$fixture/receipt" ]] && break
        sleep 0.1
    done
    local received
    received=$(cat "$fixture/receipt")
    [[ "$received" == "$3" ]] || { printf 'Expected %s, received %s\n' "$3" "$received" >&2; exit 1; }
}
check "$trusted" 1 "true 1"
check "$trusted" 5000 "true 5000"
cp -R "$trusted" "$fixture/Outside.app"
check "$fixture/Outside.app" 1 "false -1"
printf 'Sandbox menu preferences, cold launch, warm 5,000-item dispatch, and signed clone rejection passed.\n'
