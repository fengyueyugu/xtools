#!/bin/bash
# Run the signed bundle via LaunchServices so checks are attributed to the application.
set -euo pipefail
bundle=${1:-"$HOME/Applications/XTools.app"}
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$bundle/Contents/Info.plist")" == local.xtools.app ]]
result=$(mktemp "${TMPDIR:-/tmp}/xtools-access.XXXXXX")
trap 'rm -f "$result"' EXIT
/usr/bin/open -n -g -W --stdout "$result" "$bundle" --args --access-status
python3 - "$result" <<'PY'
import json,sys
with open(sys.argv[1]) as handle: data=json.load(handle)
assert isinstance(data["accessibility"],bool) and isinstance(data["screenRecording"],bool)
print(json.dumps(data,ensure_ascii=False))
PY
