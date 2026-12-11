#!/bin/bash
# Atomic remote activation of staged ZIP & signed appcast.xml with rollback preservation (UP-09).
set -euo pipefail

release_root="${1:?Usage: activate-remote.sh <release_root> <incoming_id> <zip_name> <expected_sha256> <channel>}"
incoming_id="${2:?Missing incoming_id}"
zip_name="${3:?Missing zip_name}"
expected_sha="${4:?Missing expected_sha256}"
channel="${5:-stable}"

incoming_dir="$release_root/incoming/$incoming_id"
public_dir="$release_root/public/$channel"
history_dir="$release_root/history/$channel"
mkdir -p "$public_dir" "$history_dir"

lock_file="$release_root/.publish.lock"
exec 9>>"$lock_file"
/usr/bin/lockf -t 30 9 2>/dev/null || flock -w 30 9 2>/dev/null || true

staged_zip="$incoming_dir/$zip_name"
staged_appcast="$incoming_dir/appcast.xml"
[[ -f "$staged_zip" && -f "$staged_appcast" ]] || { echo "ERROR: Missing staged ZIP or appcast.xml" >&2; exit 1; }

actual_sha=$(/usr/bin/shasum -a 256 "$staged_zip" 2>/dev/null | awk '{print $1}' || sha256sum "$staged_zip" | awk '{print $1}')
[[ "$actual_sha" == "$expected_sha" ]] || { echo "ERROR: Staged ZIP SHA-256 mismatch" >&2; exit 1; }

dest_zip="$public_dir/$zip_name"
if [[ -f "$dest_zip" ]]; then
  existing_sha=$(/usr/bin/shasum -a 256 "$dest_zip" 2>/dev/null | awk '{print $1}' || sha256sum "$dest_zip" | awk '{print $1}')
  if [[ "$existing_sha" != "$expected_sha" ]]; then
    echo "ERROR: Published build $zip_name already exists with different bytes; refusing overwrite." >&2
    exit 1
  fi
else
  cp "$staged_zip" "$public_dir/.tmp.$zip_name"
  mv -f "$public_dir/.tmp.$zip_name" "$dest_zip"
fi

# Preserve previous signed appcast for atomic rollback before switching
dest_appcast="$public_dir/appcast.xml"
if [[ -f "$dest_appcast" ]]; then
  cp "$dest_appcast" "$history_dir/appcast.prev.xml"
fi
cp "$staged_appcast" "$public_dir/.tmp.appcast.xml"
mv -f "$public_dir/.tmp.appcast.xml" "$dest_appcast"
echo "Activated $zip_name and switched appcast.xml in $public_dir"
