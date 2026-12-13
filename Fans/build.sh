#!/bin/bash
set -euo pipefail
src=$(cd "$(dirname "$0")/Hardware" && pwd)
app=${1:?Supply the containing .app path}
helper="$app/Contents/Helpers/XToolsFan"
mkdir -p "$(dirname "$helper")"
xcrun clang -std=gnu11 -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 \
  "$src/main.m" "$src/smc.c" "$src/policy.c" -framework Foundation -framework IOKit -o "$helper"
bash "$src/../../Scripts/sign-code.sh" --options runtime "$helper"
service="$app/Contents/Helpers/XToolsFanService"
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  "$src/../FanServiceProtocol.swift" "$src"/../Service/*.swift -o "$service"
bash "$src/../../Scripts/sign-code.sh" --options runtime "$service"
mkdir -p "$app/Contents/Resources"
/usr/bin/install -m 644 "$src/../Installer/manage.sh" "$app/Contents/Resources/XToolsFanInstaller.sh"
bash "$src/../seal.sh" "$app"
