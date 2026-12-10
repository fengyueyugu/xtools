#!/usr/bin/env python3
"""Exercise LaunchServices/TCC continuity using actual XTools releases at one isolated path."""
import json
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
REGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
installed = pathlib.Path.home() / "Applications/XTools.app"


def run(*args):
    return subprocess.check_output([str(a) for a in args], text=True)


def stamp(bundle):
    result = subprocess.run(["/usr/bin/codesign","-dvvv",bundle], capture_output=True, text=True, check=True)
    return re.search(r"^CDHash=(.+)$",result.stderr,re.M)[1]


def status(bundle):
    return json.loads(run(ROOT/"Scripts/access-status.sh",bundle))


def verify(bundles):
    host = status(installed)
    if not host["accessibility"] or not host["screenRecording"] or not host["certificate"]:
        raise SystemExit("等待安装版同时取得辅助功能与屏幕录制授权，再验证系统跨版本授权。")
    builds = set()
    with tempfile.TemporaryDirectory(prefix="xtools-signed-updates-") as tmp:
        app = pathlib.Path(tmp)/"XTools.app"
        try:
            for i, source in enumerate(bundles):
                staged = pathlib.Path(tmp)/"incoming.app"
                if source.is_dir():
                    run("/usr/bin/ditto",source,staged)
                else:
                    with tempfile.TemporaryDirectory(prefix=".incoming-", dir=tmp) as incoming:
                        run("/usr/bin/ditto","-x","-k",source,incoming)
                        (pathlib.Path(incoming)/"XTools.app").rename(staged)
                version = plistlib.loads((staged/"Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
                expected_hash = stamp(staged)
                if expected_hash in builds: raise SystemExit("验收必须使用不同代码哈希的构建。")
                builds.add(expected_hash)
                run("python3",ROOT/"Scripts/signing-continuity.py",installed,staged)
                if app.exists():
                    run("python3",ROOT/"Scripts/signing-continuity.py",app,staged)
                    run("bash",ROOT/"Scripts/backup-update.sh",app,staged,pathlib.Path(tmp)/"rollback")
                    app.rename(pathlib.Path(tmp)/f"previous-{i}.bundle")
                staged.rename(app)
                state = status(app)
                if state["version"] != version or state["buildHash"] != expected_hash[:12] or state["certificate"] != host["certificate"]:
                    raise SystemExit("测试进程版本或签名不符合预期。")
                print(f'{version} · {state["buildHash"]} · AX={state["accessibility"]} · Screen={state["screenRecording"]}',flush=True)
                if not state["accessibility"] or not state["screenRecording"]:
                    raise SystemExit("该构建未继承两项权限，请核对系统日志。")
        finally:
            if app.exists(): subprocess.run([REGISTER,"-u",app],capture_output=True)
            subprocess.run([REGISTER,"-f",installed],capture_output=True)
    print("两个连续升级均通过，各版本在同一测试安装路径获得原系统授权。")


if __name__ == "__main__":
    if len(sys.argv) != 4: raise SystemExit("Usage: verify-permission-upgrades.py A B C (.zip or .app)")
    verify([pathlib.Path(p).resolve() for p in sys.argv[1:]])
