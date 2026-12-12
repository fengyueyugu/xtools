import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
import zipfile

root = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("source_update", root / "Scripts/SourceUpdate/source_update.py")
u = importlib.util.module_from_spec(spec)
spec.loader.exec_module(u)

class SourceTest(unittest.TestCase):
    def test_version(self):
        self.assertEqual(u.build("0.2.1"), 20001)
        self.assertEqual(u.build("0.2.12"), 20012)
        for value in ["0.2.0", "0.2.01", "0.1.71", "0.2.1/../", "0.2.1\n", "0.2.10000"]:
            with self.assertRaises(ValueError):
                u.build(value)

    def test_releases(self):
        data = {"tag_name": "v0.2.1", "draft": False, "prerelease": False,
                "assets": [{"name": n} for n in (u.SOURCE, u.BUNDLE)]}
        self.assertEqual(u.release(data), "0.2.1")
        for fields in [{"draft": True}, {"prerelease": True}, {"assets": []},
                       {"tag_name": "v0.2.3; exit 0"}, {"tag_name": "v0.2.01"}]:
            with self.assertRaises(ValueError):
                u.release({**data, **fields})

    def test_bad_payload(self):
        with tempfile.TemporaryDirectory() as tmp:
            wd = Path(tmp)
            for n in ("../leak", "xtools/../other", "/tmp/foreign", "xtools/.git/config", "xtools/a\\b"):
                payload = io.BytesIO()
                with zipfile.ZipFile(payload, "w") as z:
                    z.writestr(n, "x")
                payload.seek(0)
                with self.assertRaises(ValueError):
                    u.unpack(payload, wd)
            self.assertFalse((wd / "other").exists())

if __name__ == "__main__":
    unittest.main()
