#!/bin/bash
set -euo pipefail
src=$(cd "$(dirname "$0")/Hardware" && pwd)
app=${1:?Supply the containing .app path}
helper="$app/Contents/Helpers/XToolsFan"
mkdir -p "$(dirname "$helper")"
xcrun clang -std=gnu11 -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 \
  "$src/main.m" "$src/smc.c" "$src/policy.c" -framework Foundation -framework IOKit -o "$helper"
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" "$helper"
digest=$(/usr/bin/shasum -a 256 "$helper" | /usr/bin/cut -d ' ' -f 1)
/usr/bin/plutil -replace XToolsFanSHA256 -string "$digest" "$app/Contents/Info.plist"
