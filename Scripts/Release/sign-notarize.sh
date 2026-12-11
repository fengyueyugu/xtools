#!/bin/bash
# Inside-out Developer ID + Hardened Runtime signing, XToolsFanSHA256 sync, notarization & stapling (UP-04).
set -euo pipefail

app_path="${1:?Usage: sign-notarize.sh <XTools.app> <out.zip> [--previous-app <old.app>]}"
out_zip="${2:?Usage: sign-notarize.sh <XTools.app> <out.zip> [--previous-app <old.app>]}"
shift 2

previous_app=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --previous-app) previous_app="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/../.." && pwd)
identity="${CODE_SIGN_IDENTITY:?Set CODE_SIGN_IDENTITY to Developer ID Application identity}"
notary_profile="${XTOOLS_NOTARY_PROFILE:-}"

if [[ "${XTOOLS_ALLOW_NON_DEVID_TEST:-0}" != "1" && "$identity" != *"Developer ID Application"* ]]; then
  echo "ERROR: Public release requires a Developer ID Application signing identity." >&2
  exit 1
fi

sign_item() {
  local target="$1"
  shift
  /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$@" "$target"
}

# 1. Sign nested Sparkle components inside-out if present
sparkle="$app_path/Contents/Frameworks/Sparkle.framework"
if [[ -d "$sparkle" ]]; then
  for nested in \
    "$sparkle/Versions/B/XPCServices/Installer.xpc" \
    "$sparkle/Versions/B/XPCServices/Downloader.xpc" \
    "$sparkle/Versions/B/Autoupdate" \
    "$sparkle/Versions/B/Updater.app" \
    "$sparkle"; do
    [[ -e "$nested" ]] && sign_item "$nested"
  done
fi

# 2. Sign XToolsTouch helper
[[ -f "$app_path/Contents/Helpers/XToolsTouch" ]] && sign_item "$app_path/Contents/Helpers/XToolsTouch"

# 3. Sign XToolsFan helper AND immediately recompute & write XToolsFanSHA256 before signing main app!
if [[ -f "$app_path/Contents/Helpers/XToolsFan" ]]; then
  sign_item "$app_path/Contents/Helpers/XToolsFan"
  fan_sha=$(/usr/bin/shasum -a 256 "$app_path/Contents/Helpers/XToolsFan" | awk '{print $1}')
  /usr/bin/plutil -replace XToolsFanSHA256 -string "$fan_sha" "$app_path/Contents/Info.plist"
fi

# 4. Sign FinderSync extension with existing entitlements
finder_ext="$app_path/Contents/PlugIns/XToolsFinder.appex"
if [[ -d "$finder_ext" ]]; then
  sign_item "$finder_ext" --entitlements "$root/Finder/Extension/Entitlements.plist"
fi

# 5. Sign main XTools.app last (sealing updated Info.plist with final XToolsFanSHA256)
sign_item "$app_path"
codesign --verify --deep --strict "$app_path"

# 6. Create submission ZIP, notarize, staple, and re-archive stapled app
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
submit_zip="$stage/submit.zip"
ditto -c -k --keepParent "$app_path" "$submit_zip"

if [[ -n "$notary_profile" ]]; then
  xcrun notarytool submit "$submit_zip" --keychain-profile "$notary_profile" --wait
  xcrun stapler staple "$app_path"
  xcrun stapler validate "$app_path"
  ditto -c -k --keepParent "$app_path" "$out_zip"
else
  if [[ "${XTOOLS_SKIP_NOTARIZATION_TEST:-0}" != "1" ]]; then
    echo "ERROR: XTOOLS_NOTARY_PROFILE is required for public notarization." >&2
    exit 1
  fi
  cp "$submit_zip" "$out_zip"
fi

if [[ -n "$previous_app" ]]; then
  python3 "$root/Scripts/signing-continuity.py" "$previous_app" "$app_path"
fi
echo "Signed and packaged $out_zip"
