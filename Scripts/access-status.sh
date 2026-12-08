#!/bin/bash
# Launch the signed bundle so diagnostics have the application's attribution.
set -euo pipefail
bundle=${1:-"$HOME/Applications/XTools.app"}
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$bundle/Contents/Info.plist")" == local.xtools.app ]]
result=$(mktemp "${TMPDIR:-/tmp}/xtools-access.XXXXXX")
trap 'unlink "$result"' EXIT
/usr/bin/open -n -g --stdout "$result" "$bundle" --args --access-status
python3 - "$result" "$bundle" <<'PY'
import json,os,sys,time
deadline=time.monotonic()+8
while time.monotonic()<deadline:
    try:
        with open(sys.argv[1]) as handle: data=json.load(handle)
    except (ValueError,OSError):
        time.sleep(0.06); continue
    if os.path.realpath(data.get("path","")) != os.path.realpath(sys.argv[2]): raise SystemExit("诊断进程的路径与目标不一致")
    if not all(isinstance(data.get(k),bool) for k in ("accessibility","screenRecording")): raise SystemExit("诊断数据不完整")
    print(json.dumps(data,ensure_ascii=False))
    break
else: raise SystemExit("XTools 权限诊断超时")
PY
