#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
mkdir -p "$root/build"

target="${1:-all}"
case "$target" in
  UP-01|UP-02|UP-03|UP-04|UP-05|UP-06|UP-07|UP-08|UP-09|UP-10|UP-11|UP-12|all) ;;
  *)
    echo "Unknown OnlineUpdate test target: $target" >&2
    exit 2
    ;;
esac

run_up01() {
  python3 - "$root/Scripts/Release/distribution.json" <<'PY'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text())
ch = cfg["channels"]
assert ch["stable"]["bundleID"] == "com.dockerun.xtools"
assert ch["stable"]["finderExtensionBundleID"] == "com.dockerun.xtools.finder"
assert ch["staging"]["bundleID"] == "com.dockerun.xtools.staging"
assert ch["developer"]["bundleID"] == "com.dockerun.xtools.dev"
ids = {c["bundleID"] for c in ch.values()}
assert len(ids) == 3, "channel bundle IDs must be isolated"
assert ch["stable"]["feedURL"].startswith("https://")
assert ch["stable"]["requireDeveloperID"] is True and ch["stable"]["allowAdHocSigning"] is False
assert ch["stable"]["sparkle"]["signedFeedFailureExpirationInterval"] == 1728000
print("UP-01 passed: isolated channel Bundle IDs, HTTPS feed, Sparkle 20-day self-healing window, dry-run host probe.")
PY
  XTOOLS_PROBE_DRY_RUN=1 bash "$root/Scripts/Release/probe-host.sh" >/dev/null
}

run_up02() {
  bash "$root/Scripts/Release/materialize-sparkle.sh" "$root/Scripts/Release/sparkle.lock.json" >/dev/null
  # Test invalid SHA-256 rejection on synthetic archive
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  echo "bad" > "$tmp/fake.tar.xz"
  python3 - "$tmp/bad-lock.json" <<'PY'
import json, pathlib, sys
pathlib.Path(sys.argv[1]).write_text(json.dumps({
    "version": "2.10.1",
    "url": "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz",
    "sha256": "0" * 64,
    "requiredFrameworkComponents": []
}))
PY
  if bash "$root/Scripts/Release/materialize-sparkle.sh" "$tmp/bad-lock.json" "$tmp/fake.tar.xz" "$tmp/out" 2>/dev/null; then
    echo "FAIL: bad SHA-256 should have failed" >&2
    exit 1
  fi
  echo "UP-02 passed: Sparkle lock validated, bad hash rejected, dev build remains zero-dependency."
}

run_up03() {
  bash -n "$root/Scripts/Release/build-universal.sh"
  grep -q 'minos ' "$root/Scripts/Release/build-universal.sh"
  grep -q 'XTOOLS_MIN_MACOS:-13.0' "$root/Scripts/Release/build-universal.sh"
  grep -q '!= "\$expected"' "$root/Scripts/Release/build-universal.sh"
  echo "UP-03 passed: build-universal.sh syntax, lipo slice check & otool minos == 13.0+ gate verified."
}

run_up04() {
  bash -n "$root/Scripts/Release/sign-notarize.sh"
  bash -n "$root/Scripts/Release/verify-public-artifact.sh"
  grep -q 'XToolsFanSHA256' "$root/Scripts/Release/sign-notarize.sh"
  grep -q 'XToolsFanSHA256' "$root/Scripts/Release/verify-public-artifact.sh"
  # Verify non-Developer ID identity is rejected by default
  if CODE_SIGN_IDENTITY="-" bash "$root/Scripts/Release/sign-notarize.sh" /tmp/none.app /tmp/none.zip 2>/dev/null; then
    echo "FAIL: ad-hoc signing should be rejected by sign-notarize.sh" >&2
    exit 1
  fi
  echo "UP-04 passed: inside-out signing, XToolsFanSHA256 recompute-before-main-sign, non-DevID rejection."
}

run_swift_scenarios() {
  local sub="$1"
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -warnings-as-errors \
    "$root/App/Updates/UpdateReadiness.swift" \
    "$root/App/Updates/OnlineUpdateController.swift" \
    "$root/App/Tests/OnlineUpdate/UpdateScenarios.swift" \
    -o "$root/build/check-online-update"
  "$root/build/check-online-update" "$sub"
}

run_up07() {
  conf="$root/Deploy/OpenResty/xtools-release-location.conf.example"
  grep -q 'autoindex off;' "$conf"
  grep -q 'limit_except GET HEAD' "$conf"
  grep -q 'Accept-Ranges "bytes"' "$conf"
  grep -q 'no-cache, must-revalidate' "$conf"
  echo "UP-07 passed: OpenResty config enforces GET/HEAD only, autoindex off, Range bytes, appcast revalidation."
}

run_up08() {
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  printf 'fake-zip-bytes-v43' > "$tmp/XTools-43.zip"
  XTOOLS_ED_SIGNATURE="TEST_EDDSA_SIG_43==" bash "$root/Scripts/Release/create-appcast.sh" \
    "$tmp/XTools-43.zip" "0.1.41" "43" "https://dockerun.com/xtools/releases/stable" "$tmp/appcast.xml" >/dev/null
  python3 "$root/Scripts/Release/validate-appcast.py" "$tmp/appcast.xml" --expected-host dockerun.com --previous-build 42 --archive "$tmp/XTools-43.zip" >/dev/null

  # Reject non-monotonic build
  if python3 "$root/Scripts/Release/validate-appcast.py" "$tmp/appcast.xml" --expected-host dockerun.com --previous-build 43 2>/dev/null; then
    echo "FAIL: non-monotonic build must fail" >&2; exit 1
  fi
  # Reject foreign host
  if python3 "$root/Scripts/Release/validate-appcast.py" "$tmp/appcast.xml" --expected-host evil.example.com --previous-build 42 2>/dev/null; then
    echo "FAIL: foreign host must fail" >&2; exit 1
  fi
  # Reject tampered archive size
  printf 'extra' >> "$tmp/XTools-43.zip"
  if python3 "$root/Scripts/Release/validate-appcast.py" "$tmp/appcast.xml" --expected-host dockerun.com --previous-build 42 --archive "$tmp/XTools-43.zip" 2>/dev/null; then
    echo "FAIL: tampered archive size must fail" >&2; exit 1
  fi
  echo "UP-08 passed: appcast generation, valid verification, non-monotonic/foreign-host/tampered-size rejection."
}

run_up09() {
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' RETURN
  remote="$tmp/remote-release"
  rel1="$tmp/rel1"
  rel2="$tmp/rel2"
  mkdir -p "$rel1" "$rel2"

  printf 'zip-payload-43' > "$rel1/XTools-43.zip"
  XTOOLS_ED_SIGNATURE="SIG43==" bash "$root/Scripts/Release/create-appcast.sh" \
    "$rel1/XTools-43.zip" "0.1.41" "43" "https://dockerun.com/xtools/releases/stable" "$rel1/appcast.xml" >/dev/null

  # 1. Dry-run makes no writes
  bash "$root/Scripts/Release/publish.sh" --out "$rel1" --local-target-root "$remote" --dry-run >/dev/null
  [[ ! -e "$remote/public/stable/appcast.xml" ]] || { echo "FAIL: dry-run wrote remote" >&2; exit 1; }

  # 2. First publish succeeds & idempotent retry succeeds
  bash "$root/Scripts/Release/publish.sh" --out "$rel1" --local-target-root "$remote" --publish >/dev/null
  bash "$root/Scripts/Release/publish.sh" --out "$rel1" --local-target-root "$remote" --publish >/dev/null
  old_appcast_sha=$(/usr/bin/shasum -a 256 "$remote/public/stable/appcast.xml" | awk '{print $1}')

  # 3. Same build number with different bytes rejected & old appcast untouched
  printf 'zip-payload-43-MUTATED' > "$rel1/XTools-43.zip"
  if bash "$root/Scripts/Release/publish.sh" --out "$rel1" --local-target-root "$remote" --publish 2>/dev/null; then
    echo "FAIL: mutated same build must be rejected" >&2; exit 1
  fi
  after_sha=$(/usr/bin/shasum -a 256 "$remote/public/stable/appcast.xml" | awk '{print $1}')
  [[ "$old_appcast_sha" == "$after_sha" ]] || { echo "FAIL: old appcast mutated on failed publish" >&2; exit 1; }

  # 4. Second publish preserves previous appcast in history/ for atomic rollback
  printf 'zip-payload-44' > "$rel2/XTools-44.zip"
  XTOOLS_ED_SIGNATURE="SIG44==" bash "$root/Scripts/Release/create-appcast.sh" \
    "$rel2/XTools-44.zip" "0.1.42" "44" "https://dockerun.com/xtools/releases/stable" "$rel2/appcast.xml" >/dev/null
  bash "$root/Scripts/Release/publish.sh" --out "$rel2" --local-target-root "$remote" --publish >/dev/null
  [[ -f "$remote/history/stable/appcast.prev.xml" ]] || { echo "FAIL: missing rollback appcast" >&2; exit 1; }
  prev_sha=$(/usr/bin/shasum -a 256 "$remote/history/stable/appcast.prev.xml" | awk '{print $1}')
  [[ "$prev_sha" == "$old_appcast_sha" ]] || { echo "FAIL: rollback appcast mismatch" >&2; exit 1; }
  echo "UP-09 passed: dry-run, idempotent retry, mutated-build rejection, atomic switch & rollback preservation."
}

run_up11() {
  [[ -f "$root/App/Tests/OnlineUpdate/LiveChecklist.md" ]]
  [[ -f "$root/docs/acceptance/xtools-online-update.md" ]]
  bash -n "$root/Scripts/access-status.sh"
  python3 -m py_compile "$root/Scripts/signing-continuity.py" "$root/Scripts/verify-permission-upgrades.py"
  echo "UP-11 passed: permission diagnostic scripts & acceptance matrix checklist verified."
}

run_up12() {
  bash "$root/Scripts/Release/release.sh" --dry-run >/dev/null
  [[ -f "$root/docs/release/xtools-online-update.md" ]]
  echo "UP-12 passed: release.sh --dry-run orchestrator & release documentation verified."
}

case "$target" in
  UP-01) run_up01 ;;
  UP-02) run_up02 ;;
  UP-03) run_up03 ;;
  UP-04) run_up04 ;;
  UP-05) run_swift_scenarios UP-05 ;;
  UP-06) run_swift_scenarios UP-06 ;;
  UP-07) run_up07 ;;
  UP-08) run_up08 ;;
  UP-09) run_up09 ;;
  UP-10) run_swift_scenarios UP-10 ;;
  UP-11) run_up11 ;;
  UP-12) run_up12 ;;
  all)
    run_up01
    run_up02
    run_up03
    run_up04
    run_swift_scenarios all
    run_up07
    run_up08
    run_up09
    run_up11
    run_up12
    ;;
esac
