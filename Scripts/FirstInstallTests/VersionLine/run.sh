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
)
echo 'PASS baseline 0.3.1 → first-parent 0.3.2 → merge 0.3.3 and exported tag distance'

python3 -B - "$tmp/src" <<'PY'
import pathlib
import subprocess
import sys
sys.path.insert(0, "Scripts/SourceUpdate")
import source_update as updater

folder = pathlib.Path(sys.argv[1])
script = folder / "Scripts/version.sh"
for version, build in [("0.2.1",20001), ("0.2.9999",29999), ("0.3.1",30001),
                       ("0.3.2",30002), ("0.4.1",40001), ("0.10.1",100001)]:
    (folder/"VERSION").write_text(version)
    (folder/"SOURCE_VERSION").write_text(version)
    assert subprocess.check_output([script,"--build"],text=True).strip()==str(build)
    assert updater.build(version)==build
    assert updater.release(dict(tag_name="v"+version, draft=False, prerelease=False,
                                assets=[dict(name=n) for n in (updater.SOURCE,updater.BUNDLE)]))==version
for version in ["0.1.71", "0.3.0", "0.3.01", "0.03.1", "0.3.10000", "0.10000.1",
                "0.3.1-rc", "1.3.1", "0.3.1/../", "0.3.1.2", "0.3.1 "]:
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
    xcrun swiftc -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos14.0" \
        App/{UpdateReadiness,OnlineUpdateController,SourceUpdate}.swift \
        "$root/Scripts/FirstInstallTests/VersionLine/main.swift" -o "$tmp/test"
    "$tmp/test"
fi
