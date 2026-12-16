#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
case "$1" in
  /*) output="$1" ;;
  *) output="$PWD/$1" ;;
esac
min_macos="${XTOOLS_MIN_MACOS:-${MACOSX_DEPLOYMENT_TARGET:-13.0}}"
build_dir="${CARGO_TARGET_DIR:-$root/../build/gesture-core-macos-${min_macos}}"
mkdir -p "$output"
MACOSX_DEPLOYMENT_TARGET="$min_macos" "${CARGO:-cargo}" build --release --locked --manifest-path "$root/Core/Cargo.toml" --target-dir "$build_dir"
xcrun clang -std=gnu11 -O2 -fblocks -Wall -Wextra -Werror "-mmacosx-version-min=${min_macos}" \
  "$root/Capture/main.c" "$build_dir/release/libgesture_recognizer.a" \
  -framework CoreFoundation -framework IOKit -framework Security -o "$output/XToolsTouch"
