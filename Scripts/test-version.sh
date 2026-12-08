#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp_repo=$(mktemp -d "${TMPDIR:-/tmp}/xtools-version.XXXXXX")
trap 'rm -rf "$temp_repo"' EXIT
git clone -q --shared --no-checkout "$PWD" "$temp_repo"
git -C "$temp_repo" checkout --detach -q ee32fc8c5664a0eb6787561278f590a452d97d36
cp Scripts/version.sh "$temp_repo/Scripts/"
for expected in 1 2; do
    git -C "$temp_repo" -c user.name=XTools -c user.email=tests@localhost -c commit.gpgsign=false commit -q --allow-empty -m test
    test "$("$temp_repo/Scripts/version.sh")" = "0.1.$expected"
    test "$("$temp_repo/Scripts/version.sh" --build)" = "$((2+expected))"
done
tip=$(git -C "$temp_repo" rev-parse HEAD)
git -C "$temp_repo" branch version-side HEAD~1
git -C "$temp_repo" switch -q version-side
git -C "$temp_repo" -c user.name=XTools -c user.email=tests@localhost -c commit.gpgsign=false commit -q --allow-empty -m 'side work'
git -C "$temp_repo" checkout -q --detach "$tip"
git -C "$temp_repo" -c user.name=XTools -c user.email=tests@localhost -c commit.gpgsign=false merge --no-ff -qm 'merge side work' version-side
test "$("$temp_repo/Scripts/version.sh")" = 0.1.4
echo 'Commit-derived versions 0.1.1, 0.1.2 and merged history 0.1.4 passed'
