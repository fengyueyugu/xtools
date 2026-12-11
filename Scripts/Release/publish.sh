#!/bin/bash
# SSH / local-fixture atomic release publisher (UP-09). Defaults to --dry-run.
set -euo pipefail

out_dir=""
host="ubuntu@dockerun.com"
mode="dry-run"
channel="stable"
local_root=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out_dir="$2"; shift 2 ;;
    --host) host="$2"; shift 2 ;;
    --channel) channel="$2"; shift 2 ;;
    --local-target-root) local_root="$2"; shift 2 ;;
    --dry-run) mode="dry-run"; shift ;;
    --publish) mode="publish"; shift ;;
    *) echo "Usage: publish.sh --out <verified_dir> [--host ubuntu@dockerun.com] [--dry-run|--publish]" >&2; exit 2 ;;
  esac
done

[[ -d "$out_dir" ]] || { echo "ERROR: Missing --out directory" >&2; exit 1; }
appcast="$out_dir/appcast.xml"
zip_file=$(ls "$out_dir"/XTools-*.zip 2>/dev/null | head -n 1 || true)
[[ -f "$appcast" && -f "$zip_file" ]] || { echo "ERROR: --out must contain appcast.xml and XTools-<build>.zip" >&2; exit 1; }

zip_name=$(basename "$zip_file")
zip_sha=$(/usr/bin/shasum -a 256 "$zip_file" | awk '{print $1}')
release_id="rel-$(date -u +%Y%m%dT%H%M%SZ)-$$"
script_dir=$(cd "$(dirname "$0")" && pwd)

if [[ "$mode" == "dry-run" ]]; then
  echo "[dry-run] Would upload $zip_name (sha256=$zip_sha) and appcast.xml to $host (channel=$channel, id=$release_id)"
  exit 0
fi

if [[ -n "$local_root" ]]; then
  # Isolated local target root for automated UP-09 testing
  incoming="$local_root/incoming/$release_id"
  mkdir -p "$incoming"
  cp "$zip_file" "$incoming/$zip_name"
  cp "$appcast" "$incoming/appcast.xml"
  bash "$script_dir/activate-remote.sh" "$local_root" "$release_id" "$zip_name" "$zip_sha" "$channel"
  exit 0
fi

# Real SSH publish with strict host key checking & batch mode
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$host" "mkdir -p ~/workspace/xtools/release/incoming/$release_id"
rsync -az --checksum -e "ssh -o BatchMode=yes -o StrictHostKeyChecking=yes" \
  "$zip_file" "$appcast" "$host:~/workspace/xtools/release/incoming/$release_id/"
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "$host" \
  "bash -s ~/workspace/xtools/release '$release_id' '$zip_name' '$zip_sha' '$channel'" < "$script_dir/activate-remote.sh"
