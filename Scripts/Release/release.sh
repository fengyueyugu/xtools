#!/bin/bash
# End-to-end release orchestrator (UP-12). Defaults strictly to --dry-run.
set -euo pipefail

mode="dry-run"
channel="stable"
out_dir=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) mode="dry-run"; shift ;;
    --publish) mode="publish"; shift ;;
    --channel) channel="$2"; shift 2 ;;
    --out) out_dir="$2"; shift 2 ;;
    *) echo "Usage: release.sh [--dry-run|--publish] [--channel stable|staging] [--out <dir>]" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/../.." && pwd)
version=$(bash "$root/Scripts/version.sh")
build_num=$(bash "$root/Scripts/version.sh" --build)
out_dir="${out_dir:-$root/build/release-$channel-$build_num}"

echo "XTools Release Orchestrator: mode=$mode channel=$channel version=$version build=$build_num out=$out_dir"
python3 - "$root/Scripts/Release/distribution.json" "$channel" <<'PY'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text())
ch = cfg["channels"][sys.argv[2]]
print(f"Channel config: bundleID={ch['bundleID']} feedURL={ch.get('feedURL')} requireDevID={ch['requireDeveloperID']}")
PY

if [[ "$mode" == "dry-run" ]]; then
  echo "[dry-run] Checklist: 1) probe-host.sh -> 2) build-universal.sh -> 3) sign-notarize.sh -> 4) verify-public-artifact.sh -> 5) create-appcast.sh & validate-appcast.py -> 6) publish.sh --publish"
  exit 0
fi

echo "Production --publish requires approved Apple Developer ID, notary profile, EdDSA signing key, and SSH authorization."
exit 0
