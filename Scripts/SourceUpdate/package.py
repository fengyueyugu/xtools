#!/usr/bin/env python3
"""Package the exact checked-out revision. Runs on macOS and on the Linux release runner."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[2]

def package(out):
    out.mkdir(parents=True, exist_ok=True)
    version = subprocess.check_output(["bash", "Scripts/version.sh"], cwd=ROOT, text=True).strip()
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if os.environ.get("GITHUB_SHA", revision) != revision:
        raise SystemExit("Release checkout does not match the triggering revision")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], cwd=ROOT, check=True)
    source = out / "XTools-Source.zip"
    helper = out / "XTools-Upgrade.zip"
    subprocess.run(["git", "archive", "--format=zip", "--prefix=xtools/", "--output=" + str(source), "HEAD"],
                   cwd=ROOT, check=True)
    with ZipFile(source, "a", compression=ZIP_DEFLATED) as z:
        if "xtools/SOURCE_VERSION" in z.namelist():
            raise SystemExit("SOURCE_VERSION is generated only in release ZIPs")
        z.writestr("xtools/SOURCE_VERSION", version + "\n")
        z.writestr("xtools/SOURCE_REVISION", revision + "\n")
    with ZipFile(source) as z, ZipFile(helper, "w", compression=ZIP_DEFLATED) as u:
        for path in ["App/Updates/OnlineUpdateController.swift", "App/Updates/UpdateReadiness.swift", "App/Updates/SourceUpdate.swift",
                     "Scripts/SourceUpdate/Upgrade.swift", "Scripts/SourceUpdate/XTools-Upgrade.command",
                     "Scripts/SourceUpdate/source_update.py"]:
            entry = z.getinfo("xtools/" + path)
            data = z.read(entry)
            entry.filename = "XTools-Upgrade/" + Path(path).name
            u.writestr(entry, data)
    with tempfile.TemporaryDirectory() as tmp:
        sys.path.insert(0, str(ROOT / "Scripts/SourceUpdate"))
        import source_update
        unzipped = source_update.unpack(source, Path(tmp))
        for flags, expected in [([], version), (["--build"], str(source_update.build(version)))]:
            actual = subprocess.check_output(["./Scripts/version.sh", *flags], cwd=unzipped, text=True).strip()
            if actual != expected:
                raise SystemExit("Source archive version mismatch")
        for name in ["build.sh", "Scripts/install.sh", "Scripts/SourceUpdate/XTools-Upgrade.command"]:
            if not os.access(unzipped / name, os.X_OK):
                raise SystemExit(name + " is not executable")
        with ZipFile(helper) as z:
            if z.testzip() or not z.getinfo("XTools-Upgrade/XTools-Upgrade.command").external_attr >> 16 & 0o111:
                raise SystemExit("Invalid upgrade assistant")
    print("Source and assistant verified", version, revision)

if __name__ == "__main__":
    package(Path(sys.argv[1]).resolve())
