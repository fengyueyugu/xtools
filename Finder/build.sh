#!/bin/bash
set -euo pipefail
finder_dir=$(cd "$(dirname "$0")" && pwd)
app_dir=${1:?Supply the containing .app path}
plugin="$app_dir/Contents/PlugIns/XToolsFinder.appex"
mkdir -p "$plugin/Contents/MacOS" "$app_dir/Contents/Resources/FinderTemplates"
cp "$finder_dir"/Templates/blank.* "$app_dir/Contents/Resources/FinderTemplates/"
cp "$finder_dir/Extension/Info.plist" "$plugin/Contents/Info.plist"
min_macos="${XTOOLS_MIN_MACOS:-${MACOSX_DEPLOYMENT_TARGET:-13.0}}"
plutil -replace LSMinimumSystemVersion -string "$min_macos" "$plugin/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "${XTOOLS_VERSION:-$(bash "$finder_dir/../Scripts/version.sh")}" "$plugin/Contents/Info.plist"
plutil -replace CFBundleVersion -string "${XTOOLS_BUILD_NUMBER:-$(bash "$finder_dir/../Scripts/version.sh" --build)}" "$plugin/Contents/Info.plist"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos${min_macos}" \
  -parse-as-library -module-name XToolsFinder -Xlinker -e -Xlinker _NSExtensionMain \
  "$finder_dir"/Shared/*.swift "$finder_dir"/Extension/*.swift \
  -o "$plugin/Contents/MacOS/XToolsFinder"
bash "$finder_dir/../Scripts/sign-code.sh" --options runtime --entitlements "$finder_dir/Extension/Entitlements.plist" "$plugin"
python3 - "$finder_dir/Host/Info.fragment.plist" "$app_dir/Contents/Info.plist" <<'PY'
import plistlib, sys
from pathlib import Path
fragment, app = map(Path, sys.argv[1:])
fields = plistlib.loads(app.read_bytes())
for key, rows in plistlib.loads(fragment.read_bytes()).items():
    target = fields.setdefault(key, [])
    for row in rows:
        if row not in target:
            target.append(row)
app.write_bytes(plistlib.dumps(fields, sort_keys=False))
PY
