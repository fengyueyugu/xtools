#!/bin/bash
# Materialize and verify locked Sparkle.framework into a cache or target Frameworks dir.
set -euo pipefail

lock_file="${1:-$(cd "$(dirname "$0")" && pwd)/sparkle.lock.json}"
archive_path="${2:-}"
out_dir="${3:-}"

[[ -f "$lock_file" ]] || { echo "Missing sparkle lock file: $lock_file" >&2; exit 1; }

python3 - "$lock_file" "$archive_path" "$out_dir" <<'PY'
import hashlib, json, pathlib, shutil, subprocess, sys, tarfile

lock = json.loads(pathlib.Path(sys.argv[1]).read_text())
archive_arg = sys.argv[2]
out_arg = sys.argv[3]

version = lock.get("version", "")
expected_sha = lock.get("sha256", "")
url = lock.get("url", "")
if not version or not url.startswith("https://"):
    raise SystemExit("Invalid sparkle.lock.json version or HTTPS URL")

if not archive_arg:
    print(f"Sparkle lock validated: version={version} url={url}")
    sys.exit(0)

archive = pathlib.Path(archive_arg)
if not archive.is_file():
    raise SystemExit(f"Archive not found: {archive}")

actual_sha = hashlib.sha256(archive.read_bytes()).hexdigest()
if expected_sha != "pending-verified-release-archive-sha256" and actual_sha != expected_sha:
    raise SystemExit(f"SHA-256 mismatch: expected {expected_sha}, got {actual_sha}")

if out_arg:
    out = pathlib.Path(out_arg)
    out.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, "r:*") as tf:
        tf.extractall(out)
    fw = out / "Sparkle.framework"
    if not fw.exists():
        raise SystemExit("Extracted archive missing Sparkle.framework")
    for rel in lock.get("requiredFrameworkComponents", []):
        if not (out / rel).exists():
            raise SystemExit(f"Incomplete Sparkle.framework: missing {rel}")
    print(f"Materialized Sparkle {version} -> {fw}")
PY
