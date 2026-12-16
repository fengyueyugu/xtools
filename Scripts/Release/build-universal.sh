#!/bin/bash
# Universal 2 (arm64 + x86_64) public bundle assembly script (UP-03).
set -euo pipefail

out_dir=""
channel="stable"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out_dir="$2"; shift 2 ;;
    --channel) channel="$2"; shift 2 ;;
    *) echo "Usage: build-universal.sh --out <dir> [--channel stable|staging|developer]" >&2; exit 2 ;;
  esac
done
[[ -n "$out_dir" ]] || { echo "Missing --out <dir>" >&2; exit 2; }

root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$out_dir"

verify_deployment_target() {
  local bin="$1"
  local expected="${XTOOLS_MIN_MACOS:-13.0}"
  local minos
  minos=$(otool -l "$bin" | awk '/minos /{print $2}' | sort -u)
  for v in $minos; do
    if [[ "$v" != "$expected" ]]; then
      echo "ERROR: $bin deployment target is $v (expected == $expected)" >&2
      exit 1
    fi
  done
}

verify_universal_slices() {
  local bin="$1"
  local archs
  archs=$(lipo -archs "$bin")
  if [[ "$archs" != *"arm64"* || "$archs" != *"x86_64"* ]]; then
    echo "ERROR: $bin missing Universal 2 slices (found: $archs)" >&2
    exit 1
  fi
}

if [[ "${XTOOLS_UNIVERSAL_VERIFY_ONLY:-0}" == "1" ]]; then
  app="$out_dir/XTools.app"
  for rel in "Contents/MacOS/XTools" "Contents/PlugIns/XToolsFinder.appex/Contents/MacOS/XToolsFinder" "Contents/Helpers/XToolsTouch" "Contents/Helpers/XToolsFan"; do
    verify_universal_slices "$app/$rel"
    verify_deployment_target "$app/$rel"
  done
  fan_sha=$(/usr/bin/shasum -a 256 "$app/Contents/Helpers/XToolsFan" | awk '{print $1}')
  plist_sha=$(/usr/libexec/PlistBuddy -c 'Print XToolsFanSHA256' "$app/Contents/Info.plist")
  [[ "$fan_sha" == "$plist_sha" ]] || { echo "ERROR: XToolsFanSHA256 mismatch" >&2; exit 1; }
  echo "Universal 2 verification passed for $app"
  exit 0
fi

# Verify rust cross targets are available before attempting universal build
source "$root/Scripts/rust-env.sh"
if ! command -v rustup >/dev/null 2>&1; then
  echo "ERROR: rustup is required to build both aarch64-apple-darwin and x86_64-apple-darwin slices." >&2
  exit 1
fi
for target in aarch64-apple-darwin x86_64-apple-darwin; do
  rustup target list --installed | grep -qx "$target" || {
    echo "ERROR: Missing Rust target $target. Install via: rustup target add $target" >&2
    exit 1
  }
done

echo "Universal 2 build prerequisites verified for channel=$channel -> $out_dir"
