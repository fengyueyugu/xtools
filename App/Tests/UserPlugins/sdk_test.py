"""Exercise the public command-line contract in a private HOME."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[3]
KIT = ROOT / "docs/plugins/v1"
TOOL = KIT / "xtplugin.py"


class KitTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.base = self.home / "Library/Application Support/XTools"
        self.src = self.home / "含 空格 ' src"
        self.out = self.home / "交付 $ '"
        self.src.mkdir()
        self.manifest = dict(schemaVersion=1, apiVersion=1, id="my.clock", version="1.0.0",
                             name="小钟", entry="index.html", sidebar={"icon":"clock"}, capabilities=[])
        self.save()
        (self.src / "index.html").write_text('<meta charset="utf-8"><p>你好</p>', encoding="utf-8")

    def save(self):
        (self.src / "manifest.json").write_text(json.dumps(self.manifest), encoding="utf-8")

    def cli(self, *args, ok=True):
        run = subprocess.run([sys.executable, "-I", "-B", str(TOOL), *map(str,args)],
                             env=dict(os.environ, HOME=str(self.home)), text=True, capture_output=True, timeout=15)
        self.assertEqual(run.returncode == 0, ok, run.stderr + run.stdout)
        if ok:
            return json.loads(run.stdout)
        self.assertNotIn("Traceback", run.stderr)

    def pack(self, **kwargs):
        return self.cli("pack", self.src, "--output-dir", self.out, "--install", "--wait", 0, **kwargs)

    def test_package_then_install(self):
        report = self.pack()
        self.assertEqual(report["status"], "installed")
        self.assertEqual(report["group"], "用户自定义")
        package = self.out / "my.clock-1.0.0.xtplugin"
        self.assertEqual(str(package), report["package"])
        with zipfile.ZipFile(package) as archive:
            self.assertEqual(sorted(archive.namelist()), ["index.html","manifest.json"])
        record = self.base / "Plugins/my.clock.json"
        self.assertEqual(hashlib.sha256(record.read_bytes()).hexdigest(), report["digest"])
        self.assertEqual(self.cli("install", package, "--wait", 0)["digest"], report["digest"])
        self.assertEqual(self.cli("status", "my.clock")["status"], "installed")
        self.assertNotEqual(self.cli("status", "my.clock")["status"], "registered")

    def test_no_unrequested_replacement(self):
        first = self.pack()
        orig = Path(first["package"]).read_bytes()
        (self.src / "index.html").write_text("changed")
        self.pack(ok=False)
        self.assertEqual(orig, Path(first["package"]).read_bytes())
        self.manifest["version"] = "1.0.1"
        self.save()
        self.pack(ok=False)
        self.assertEqual(self.cli("status","my.clock")["digest"], first["digest"])
        launch = self.cli("pack", self.src, "--output-dir", self.out, "--install", "--upgrade", "--wait", 0)
        self.assertNotEqual(launch["digest"], first["digest"])
        self.cli("install", first["package"], "--upgrade", "--wait", 0, ok=False)

    def test_invalid_manifest(self):
        for field, value in [("entry","../index.html"),("schemaVersion",2),("apiVersion",True),
                             ("id",".."),("name"," \n"),("version","1.0"),
                             ("capabilities",["shell"]),("preload","p.js")]:
            with self.subTest(field=field):
                (self.src / "manifest.json").write_text(json.dumps({**self.manifest,field:value}))
                self.pack(ok=False)
        self.assertFalse((self.base/"Plugins/my.clock.json").exists())

    def test_reject_links_and_ambiguous_paths(self):
        (self.src / "link.js").symlink_to(self.src / "index.html")
        self.pack(ok=False)
        archive = self.home / "bad.xtplugin"
        for path in ["../e.js", "INDEX.html", "/tmp/a.js","foo\\e.js","inner/.hidden.js"]:
            with zipfile.ZipFile(archive, "w") as z:
                z.writestr("manifest.json", json.dumps(self.manifest))
                z.writestr("index.html", "OK")
                z.writestr(path, "X")
            self.cli("install", archive, "--wait", 0, ok=False)
        self.assertFalse((self.home/"e.js").exists())

    def test_archive_limits_and_stale_receipt(self):
        (self.src / "big.js").write_bytes(b" " * (9*1024*1024))
        self.pack(ok=False)
        (self.src / "big.js").unlink()
        report = self.pack()
        folder = self.base / "PluginState"
        folder.mkdir(exist_ok=True)
        receipt = folder/"catalog.json"
        for pid,digest,status in [(999999999,report["digest"],"installed"),(os.getpid(),"0"*64,"installed"),
                                  (os.getpid(),report["digest"],"registered")]:
            receipt.write_text(json.dumps({"pid":pid,"active":{"my.clock":digest}}))
            self.assertEqual(self.cli("status","my.clock")["status"],status)

    def test_report_unusable_scripts_before_install(self):
        for markup in ['<script>alert("inline")</script>', '<button onclick="x()">click</button>',
                       '<script src="missing.js"></script>', '<link rel="stylesheet" href="https://example.invalid/site.css">',
                       '<base href="https://example.invalid">']:
            with self.subTest(markup=markup):
                (self.src / "index.html").write_text(markup)
                self.pack(ok=False)
        self.assertFalse((self.base/"Plugins/my.clock.json").exists())

    def test_examples(self):
        for case in ["palette", "class-bell"]:
            report = self.cli("pack", KIT / "examples" / case, "--output-dir", self.out, "--install", "--wait", 0)
            self.assertTrue(Path(report["package"]).is_file())
        self.assertEqual(len(list((self.base/"Plugins").glob("*.json"))),2)


if __name__ == "__main__":
    unittest.main()
