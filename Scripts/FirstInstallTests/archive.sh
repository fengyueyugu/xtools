#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/outer/project/Scripts"
git init -q "$tmp/outer"
cp Scripts/version.sh "$tmp/outer/project/Scripts/"
cd "$tmp/outer/project"
if Scripts/version.sh >"$tmp/missing" 2>&1; then echo "missing metadata accepted"; exit 1; fi
grep -q 'git clone .*github.com/fengyueyugu/xtools' "$tmp/missing"
echo "0.2.1" > VERSION
echo "0.2.8" > SOURCE_VERSION
test "$(Scripts/version.sh)" = "0.2.8"
test "$(Scripts/version.sh --build)" = 20008
echo "bad" >SOURCE_VERSION
if Scripts/version.sh >"$tmp/bad" 2>&1; then echo "malformed metadata accepted"; exit 1; fi
mv SOURCE_VERSION "$tmp/used"
git init -q
git add VERSION Scripts/version.sh
commit() { git -c user.name=Fixture -c user.email=fixture@localhost -c commit.gpgsign=false commit -qm "$1" --allow-empty; }
commit base
test "$(Scripts/version.sh)" = "0.2.1"
test "$(Scripts/version.sh --build)" = 20001
commit next
test "$(Scripts/version.sh)" = "0.2.2"
test "$(Scripts/version.sh --build)" = 20002
commit next
test "$(Scripts/version.sh)" = "0.2.3"
echo "PASS archive outside repository, malformed metadata, parent checkout isolation and 0.2.1 → 0.2.2 → 0.2.3"
