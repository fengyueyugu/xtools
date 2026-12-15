import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

root = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("source_update", root / "Scripts/SourceUpdate/source_update.py")
u = importlib.util.module_from_spec(spec)
spec.loader.exec_module(u)

class SourceTest(unittest.TestCase):
    def test_version(self):
        self.assertEqual(u.build("0.2.0"), 20000)
        self.assertEqual(u.build("0.2.1"), 20001)
        self.assertEqual(u.build("0.2.12"), 20012)
        for value in ["0.1.0", "0.2.01", "0.1.71", "0.2.1/../", "0.2.1\n", "0.2.10000"]:
            with self.assertRaises(ValueError):
                u.build(value)

    def test_major_versions(self):
        for version, expected in [("0.3.0", 30000), ("0.3.2", 30002), ("0.4.0", 40000),
                                  ("0.9999.9999", 99999999), ("1.0.0", 100000000),
                                  ("1.3.1", 100030001), ("2.0.0", 200000000)]:
            with self.subTest(version=version):
                self.assertEqual(u.build(version), expected)
                release = {"tag_name": "v" + version, "draft": False, "prerelease": False,
                           "assets": [{"name": n} for n in (u.SOURCE, u.BUNDLE)]}
                self.assertEqual(u.release(release), version)
        for value in ["1.0", "1.00.0", "01.0.0", "1.0.00", "1..0", "1.0.-1", "1.+1.2",
                      "v1.0.0", "1.0.0-beta.1", "1.0.0+test", "1.0.0/../", "10000.0.0"]:
            with self.assertRaises(ValueError):
                u.build(value)

    def test_prevent_downgrade_across_major_versions(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(u, "CACHE", Path(folder)), \
                patch.object(u, "installed", return_value=100000000), patch.object(u, "metadata") as fetch:
            for version in ["0.9999.9999", "1.0.0"]:
                with self.assertRaisesRegex(ValueError, "相同或更高版本"):
                    u.prepare(version, Path(folder))
                with self.assertRaisesRegex(ValueError, "本机版本已变化"):
                    u.apply(version, Path(folder), False)
            fetch.assert_not_called()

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
