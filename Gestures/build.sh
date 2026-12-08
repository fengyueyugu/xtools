#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
case "$1" in
  /*) output="$1" ;;
  *) output="$PWD/$1" ;;
esac
build_dir="${CARGO_TARGET_DIR:-$root/../build/gesture-core}"
mkdir -p "$output"
MACOSX_DEPLOYMENT_TARGET=14.0 "${CARGO:-cargo}" build --release --locked --manifest-path "$root/Core/Cargo.toml" --target-dir "$build_dir"
xcrun clang -std=gnu11 -O2 -fblocks -Wall -Wextra -Werror -mmacosx-version-min=14.0 \
  "$root/Capture/main.c" "$build_dir/release/libgesture_recognizer.a" \
  -framework CoreFoundation -framework IOKit -framework Security -o "$output/XToolsTouch"
