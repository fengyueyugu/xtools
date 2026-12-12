"""Exercise detached update results in a disposable home, without closing any app."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/SourceUpdate/source_update.py"


class InstallerTests(unittest.TestCase):
    def run_install(self, exit_code):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            info = home / "Applications/XTools.app/Contents/Info.plist"
            info.parent.mkdir(parents=True)
            info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.xtools.app", "CFBundleVersion": "20001"}))
            work = home / "Library/Caches/XTools/SourceUpdates" / str(uuid.uuid4())
            installer = work / "xtools/Scripts/install.sh"
            installer.parent.mkdir(parents=True)
            installer.write_text(f'echo "fixture" > "$HOME/ran"\nexit {exit_code}\n')
            result = subprocess.run(
                [sys.executable, "-I", "-B", str(SCRIPT), "apply-detached", "0.2.12", str(work)],
                env={**os.environ, "HOME": str(home)}, capture_output=True, text=True, timeout=12,
            )
            deadline = time.monotonic() + 4
            while work.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue((home / "ran").exists())
            self.assertFalse(work.exists())
            return result

    def test_install_rejection_is_reported(self):
        result = self.run_install(1)
        self.assertNotEqual(result.returncode, 0, "the host must not record a rejected install as successful")
        self.assertIn("ERROR ", result.stdout)

    def test_success(self):
        self.assertEqual(self.run_install(0).returncode, 0)


if __name__ == "__main__":
    unittest.main()
