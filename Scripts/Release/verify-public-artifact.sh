#!/bin/bash
# Verify signed & notarized public release archive (UP-04).
set -euo pipefail

zip_path="${1:?Usage: verify-public-artifact.sh <XTools-<build>.zip> [--previous-app <old.app>] [--skip-gatekeeper]}"
shift
previous_app=""
skip_gatekeeper=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --previous-app) previous_app="$2"; shift 2 ;;
    --skip-gatekeeper) skip_gatekeeper=1; shift ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/../.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

ditto -x -k "$zip_path" "$stage"
app="$stage/XTools.app"
[[ -d "$app" ]] || { echo "ERROR: Archive missing XTools.app" >&2; exit 1; }

codesign --verify --deep --strict "$app"

# Verify XToolsFanSHA256 matches signed binary byte-for-byte
if [[ -f "$app/Contents/Helpers/XToolsFan" ]]; then
  actual_sha=$(/usr/bin/shasum -a 256 "$app/Contents/Helpers/XToolsFan" | awk '{print $1}')
  plist_sha=$(/usr/libexec/PlistBuddy -c 'Print XToolsFanSHA256' "$app/Contents/Info.plist")
  [[ "$actual_sha" == "$plist_sha" ]] || {
    echo "ERROR: XToolsFanSHA256 mismatch (plist=$plist_sha actual=$actual_sha)" >&2
    exit 1
  }
fi

if [[ "$skip_gatekeeper" != "1" ]]; then
  spctl --assess --type execute --verbose=2 "$app"
  xcrun stapler validate "$app"
fi

if [[ -n "$previous_app" ]]; then
  python3 "$root/Scripts/signing-continuity.py" "$previous_app" "$app"
fi
echo "Public artifact verification passed: $zip_path"
