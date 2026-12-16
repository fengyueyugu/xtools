#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
root="$PWD"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/xtools-release-line.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Use a disposable repository so the release itself still starts at the requested patch.
mkdir -p "$tmp/source/Scripts"
cp Scripts/{version.sh,archive-ref} "$tmp/source/Scripts/"
cp .gitattributes "$tmp/source/"
(
    cd "$tmp/source"
    git init -q
    git config user.name Fixture
    git config user.email fixture@localhost
    git config commit.gpgsign false
    git config tag.gpgSign false
    echo "0.2.28" > VERSION
    git add . && git commit -qm previous
    git tag v0.2.28
    echo "0.3.1" > VERSION
    git commit -qam baseline
    test "$(Scripts/version.sh)" = 0.3.1
    test "$(Scripts/version.sh --build)" = 30001
    git tag v0.3.1
    git commit -qm next --allow-empty
    test "$(Scripts/version.sh)" = 0.3.2
    test "$(Scripts/version.sh --build)" = 30002
    git archive --prefix=src/ HEAD | tar -xf - -C "$tmp"
    test "$("$tmp/src/Scripts/version.sh")" = 0.3.2
    git branch side HEAD
    git switch -q side
    git commit -qm topic --allow-empty
    git commit -qm topic2 --allow-empty
    git switch -q -
    git merge --no-ff -qm merge side
    test "$(Scripts/version.sh)" = 0.3.3
    test "$(Scripts/version.sh --build)" = 30003
    for series in 0.4 1.0 2.0; do
        echo "$series.0" > VERSION
        git commit -qam "start $series"
        test "$(Scripts/version.sh)" = "$series.0"
        git tag "v$series.0"
        git archive --prefix="export-$series/" HEAD | tar -xf - -C "$tmp"
        test "$("$tmp/export-$series/Scripts/version.sh")" = "$series.0"
        git commit --allow-empty -qm "next $series"
        test "$(Scripts/version.sh)" = "$series.1"
        git archive --prefix="next-$series/" HEAD | tar -xf - -C "$tmp"
        test "$("$tmp/next-$series/Scripts/version.sh")" = "$series.1"
    done
    echo "1.0.9999" > VERSION
    git commit -qam "patch boundary"
    test "$(Scripts/version.sh --build)" = 100009999
    git commit --allow-empty -qm "no silent carry"
    if Scripts/version.sh > "$tmp/overflow" 2>&1; then echo "patch overflow accepted"; exit 1; fi
)
echo 'PASS baseline 0.3.1 → first-parent 0.3.2 → merge 0.3.3, series resets 0.4.0/1.0.0/2.0.0, tag distance and overflow'

python3 -B - "$tmp/src" <<'PY'
import pathlib
import subprocess
import sys
sys.path.insert(0, "Scripts/SourceUpdate")
import source_update as updater

folder = pathlib.Path(sys.argv[1])
script = folder / "Scripts/version.sh"
for version, build in [("0.2.0",20000), ("0.2.1",20001), ("0.2.9999",29999), ("0.3.0",30000),
                       ("0.3.1",30001), ("0.3.2",30002), ("0.4.0",40000), ("0.4.1",40001),
                       ("0.10.1",100001), ("0.9999.9999",99999999), ("1.0.0",100000000),
                       ("1.0.1",100000001), ("1.3.1",100030001), ("2.0.0",200000000),
                       ("9999.9999.9999",999999999999)]:
    (folder/"VERSION").write_text(version)
    (folder/"SOURCE_VERSION").write_text(version)
    assert subprocess.check_output([script,"--build"],text=True).strip()==str(build)
    assert updater.build(version)==build
    assert updater.release(dict(tag_name="v"+version, draft=False, prerelease=False,
                                assets=[dict(name=n) for n in (updater.SOURCE,updater.BUNDLE)]))==version
for version in ["0.0.0", "0.1.71", "0.3.01", "0.03.1", "0.3.10000", "0.10000.1",
                "0.3.1-rc", "01.3.1", "1.00.0", "1.0.00", "1.0.0+build", "1.0", "10000.0.0", "0.3.1/../", "0.3.1.2", "0.3.1 "]:
    (folder/"SOURCE_VERSION").write_text(version)
    assert subprocess.run([script],capture_output=True).returncode!=0
    try:
        updater.build(version)
    except ValueError:
        continue
    raise AssertionError(version)
print("PASS shell and Python release parsing and invalid versions")
PY

if [[ "$(uname -s)" == Darwin ]]; then
    xcrun swiftc -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos13.0" \
        App/Updates/{UpdateReadiness,OnlineUpdateController,SourceUpdate}.swift \
        "$root/Scripts/FirstInstallTests/VersionLine/main.swift" -o "$tmp/test"
    "$tmp/test"
fi
