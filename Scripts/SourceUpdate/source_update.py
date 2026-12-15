#!/usr/bin/env python3
"""Developer-channel updater. Only a GitHub-attested source archive can reach build.sh."""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile

REPO = "fengyueyugu/xtools"
WORKFLOW = REPO + "/.github/workflows/source-release.yml"
RELEASES = "https://github.com/" + REPO + "/releases/"
SOURCE = "XTools-Source.zip"
BUNDLE = "XTools-Source.sigstore.json"
GH_VERSION = "2.107.0"
# The official GitHub CLI release checksums. No credentials or repository tokens are needed.
CLI = {
    "arm64": "91e143fc21df77ec3130b7e68711f71075dd6aae330296f25fc8819a2f574fbe",
    "amd64": "fdaeb8bc75e2af94ef5beb57723c9d7521e546070479dffa370f98de95f006be",
}
HOME = Path.home()
APP = HOME / "Applications/XTools.app"
CACHE = HOME / "Library/Caches/XTools/SourceUpdates"
MAX_ZIP = 96 * 1024 * 1024

def build(version):
    part = r"(0|[1-9][0-9]{0,3})"
    match = re.fullmatch(r"\.".join([part] * 3), version)
    if not match:
        raise ValueError("版本号格式不受支持")
    major, minor, patch = map(int, match.groups())
    if major == 0 and minor < 2:
        raise ValueError("版本号格式不受支持")
    return (major * 10000 + minor) * 10000 + patch

def release(data):
    if data.get("draft") is not False or data.get("prerelease") is not False:
        raise ValueError("不是正式发布版")
    tag = data.get("tag_name", "")
    if not tag.startswith("v"):
        raise ValueError("缺少版本标签")
    build(tag[1:])
    if not {SOURCE, BUNDLE}.issubset({x.get("name") for x in data.get("assets", [])}):
        raise ValueError("发布尚未包含源码包和签名证明")
    return tag[1:]

def fetch(url, path, limit, timeout):
    assert url.startswith("https://")
    args = ["/usr/bin/curl", "-q", "--proto", "=https", "--proto-redir", "=https", "--location",
            "--max-redirs", "5", "--fail", "--silent", "--connect-timeout", "12",
            "--max-time", str(timeout), "--max-filesize", str(limit),
            "-H", "Cache-Control: no-cache", "-H", "User-Agent: XTools-Source-Updater",
            "--output", str(path), url]
    for attempt in range(2):
        command = args
        if attempt and path.exists() and 0 < path.stat().st_size < limit and limit >= MAX_ZIP:
            command = args[:2] + ["--continue-at", "-"] + args[2:]
        p = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if p.returncode == 0 and path.is_file() and 0 < path.stat().st_size <= limit:
            return
        if timeout < 30 or p.returncode not in (18, 28, 35, 52, 56):
            break
    raise RuntimeError("无法从 GitHub 下载，请确认网络后重试")

def metadata(version=None):
    if version: build(version)
    resource = "download/v" + version if version else "latest/download"
    with tempfile.TemporaryDirectory(prefix="xtools-check-") as tmp:
        path = Path(tmp) / "data.json"
        fetch(RELEASES + resource + "/XTools-Release.json", path, 128 * 1024, 24)
        try:
            return json.loads(path.read_bytes())
        except ValueError:
            raise ValueError("GitHub 返回了无效的版本信息") from None

def sha256(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def verifier(work):
    # Use the locally installed GitHub CLI if it supports all policy checks.
    for name in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]:
        if not os.access(name, os.X_OK):
            continue
        help_text = subprocess.run([name, "attestation", "verify", "--help"], capture_output=True,
                                   timeout=10, check=False).stdout
        if all(flag in help_text for flag in [b"--source-ref", b"--source-digest", b"--deny-self-hosted-runners"]):
            return name
    arch = "arm64" if platform.machine() == "arm64" else "amd64"
    name = "gh_" + GH_VERSION + "_macOS_" + arch
    archive = CACHE / (name + ".zip")
    if not archive.is_file() or sha256(archive) != CLI[arch]:
        local = work / "verifier.zip"
        fetch("https://github.com/cli/cli/releases/download/v" + GH_VERSION + "/" + name + ".zip",
              local, MAX_ZIP, 240)
        if sha256(local) != CLI[arch]:
            raise ValueError("GitHub 验签工具校验失败")
        os.replace(local, archive)
    cli = work / "gh"
    with zipfile.ZipFile(archive) as z:
        cli.write_bytes(z.read(name + "/bin/gh"))
    cli.chmod(0o700)
    return str(cli)

def verify(work, commit):
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise ValueError("版本未绑定有效提交")
    gh = verifier(work)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GH_", "GITHUB_"))}
    env.update(GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1", GH_CONFIG_DIR=str(work / "gh-config"))
    proc = subprocess.run([gh, "attestation", "verify", str(work / SOURCE), "--bundle", str(work / BUNDLE),
                           "--repo", REPO, "--signer-workflow", WORKFLOW, "--source-ref", "refs/heads/main",
                           "--source-digest", commit, "--deny-self-hosted-runners"],
                          env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          timeout=180)
    if proc.returncode:
        raise ValueError("源码签名或来源校验失败，未执行下载的代码。请确认网络能访问 GitHub 和 Sigstore")

def unpack(archive, work):
    # Check the entire index first. Never follow links or extract outside this private directory.
    with zipfile.ZipFile(archive) as z:
        entries = z.infolist()
        if len(entries) > 5000 or sum(x.file_size for x in entries) > MAX_ZIP * 4:
            raise ValueError("源码包大小超出限制")
        seen = set()
        for entry in entries:
            p = PurePosixPath(entry.filename)
            mode = entry.external_attr >> 16
            key = str(p).casefold()
            if (not p.parts or p.parts[0] != "xtools" or ".." in p.parts or ".git" in key.split("/")
                    or "\\" in entry.filename or key in seen or mode & 0o170000 not in (0, stat.S_IFDIR, stat.S_IFREG)):
                raise ValueError("源码包路径或文件类型无效")
            seen.add(key)
        for entry in entries:
            dest = Path(z.extract(entry, work))
            if not entry.is_dir():
                dest.chmod(0o700 if entry.external_attr >> 16 & 0o111 else 0o600)
    return work / "xtools"

def installed():
    if APP.is_symlink() or not APP.is_dir():
        raise ValueError("请先将本地版安装在 ~/Applications/XTools.app")
    info = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "local.xtools.app":
        raise ValueError("安装路径不是 XTools 本地源码版")
    return int(info["CFBundleVersion"])

def environment():
    # Applications launched from Finder usually do not have Homebrew or rustup in PATH.
    env = {k: v for k, v in os.environ.items() if k in {
        "HOME", "TMPDIR", "USER", "LOGNAME", "SHELL", "LANG", "LC_CTYPE", "DEVELOPER_DIR"
    }}
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + str(HOME / ".cargo/bin")
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return env

def stage(message):
    print(message, flush=True)

def prune_stale_cache(max_age_seconds=3600):
    if not CACHE.is_dir():
        return
    now = time.time()
    for child in CACHE.iterdir():
        if child.is_dir() and re.fullmatch(r"[0-9A-Fa-f-]{36}", child.name):
            try:
                if now - child.stat().st_mtime > max_age_seconds:
                    shutil.rmtree(child, ignore_errors=True)
            except OSError:
                pass

def tail_error_line(log_path):
    try:
        lines = [ln.strip() for ln in log_path.read_text(errors="replace").splitlines() if ln.strip()]
        for ln in reversed(lines[-20:]):
            if any(k in ln.lower() for k in ("error:", "fatal:", "terminated", "failed", "失败", "不符", "无法")):
                return ln[:140]
        return lines[-1][:140] if lines else ""
    except OSError:
        return ""

def prepare(version, work):
    prune_stale_cache()
    number = build(version)
    if installed() >= number:
        raise ValueError("本机已是相同或更高版本")
    stage("正在核对 GitHub Release…")
    info = metadata(version)
    if release(info) != version:
        raise ValueError("版本不一致")
    commit = info.get("target_commitish", "")
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise ValueError("发布记录未绑定提交")
    for name, limit in [(SOURCE, MAX_ZIP), (BUNDLE, 4 * 1024 * 1024)]:
        entry = next(x for x in info["assets"] if x["name"] == name)
        stage("正在下载源码包…" if name == SOURCE else "正在下载签名证明…")
        path = work / name
        fetch("https://github.com/" + REPO + "/releases/download/v" + version + "/" + name, path, limit, 300)
        if entry.get("size") != path.stat().st_size or entry.get("digest") != "sha256:" + sha256(path):
            raise ValueError("下载的文件与发布记录不符")
    stage("正在校验来源与签名，首次使用可能需要下载 GitHub 验签工具…")
    verify(work, commit)
    source = unpack(work / SOURCE, work)
    if (source / "SOURCE_VERSION").read_text().strip() != version or (source / "SOURCE_REVISION").read_text().strip() != commit:
        raise ValueError("源码版本与目标版本不符")
    env = environment()
    stage("正在本机编译（1/4 编译手势核心）…")
    log_path = work / "build.log"
    with log_path.open("wb") as log:
        proc = subprocess.Popen(["/bin/bash", "build.sh"], cwd=source, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, env=env)
        assert proc.stdout is not None
        for raw in proc.stdout:
            log.write(raw)
            log.flush()
            text = raw.decode("utf-8", errors="replace")
            if "XToolsTouch" in text:
                stage("正在本机编译（2/4 构建扩展与风扇组件）…")
            elif "XToolsFan" in text:
                stage("正在本机编译（3/4 编译 Swift 主程序，约需 1 分钟）…")
            elif "已构建" in text:
                stage("正在本机编译（4/4 打包校验完成）…")
        rc = proc.wait(timeout=1800)
        if rc != 0:
            detail = tail_error_line(log_path)
            shutil.copyfile(log_path, CACHE / "last-build-error.log")
            suffix = f"（{detail}）" if detail else ""
            raise RuntimeError("编译未完成" + suffix)
        stage("正在核对安装包签名与旧版身份…")
        check_install(source, number, log, env)

def check_install(source, number, log, env):
    result = subprocess.run(["/bin/bash", "Scripts/install.sh", "--check", "--online", str(number)],
                            cwd=source, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=120)
    if result.returncode:
        raise RuntimeError("安装预检失败，请核对版本、签名身份与本机安装路径")

def apply(version, work, require_closed):
    number = build(version)
    if installed() >= number:
        raise ValueError("本机版本已变化，请重新检查")
    source = work / "xtools"
    env = environment()
    log_path = work / "install.log"
    with log_path.open("wb") as log:
        mode = "--online-closed" if require_closed else "--online"
        proc = subprocess.run(["/bin/bash", "Scripts/install.sh", mode, str(number)],
                              cwd=source, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=180)
        if proc.returncode != 0:
            shutil.copyfile(log_path, CACHE / "last-install-error.log")
            if proc.returncode == 9:
                raise RuntimeError("旧版仍在运行，已保留原安装。请先完全退出旧版再试。")
            detail = tail_error_line(log_path)
            suffix = f"（{detail}）" if detail else ""
            raise RuntimeError("替换未完成" + suffix)

def main(args):
    os.umask(0o077)
    if args == ["check"]:
        print(release(metadata()))
        return
    if len(args) != 3 or args[0] not in ("prepare", "apply", "apply-closed", "apply-detached"):
        raise ValueError("需要指定更新步骤和目标版本")
    action, version, directory = args
    build(version)
    work = Path(directory)
    if work.parent.resolve() != CACHE.resolve() or work.is_symlink() or not re.fullmatch(r"[0-9A-Fa-f-]{36}", work.name):
        raise ValueError("更新临时目录无效")
    if action == "prepare":
        work.mkdir(mode=0o700, parents=True, exist_ok=False)
        try:
            prepare(version, work)
        except BaseException:
            shutil.rmtree(work, ignore_errors=True)
            raise
    elif action == "apply-detached":
        # Detach into a new POSIX session (setsid) with closed pipes so stopping the host XTools.app
        # never kills or SIGPIPEs the installer process before replacement & relaunch finish.
        script_path = str(Path(__file__).resolve())
        # Keep the worker independent, but report its actual exit code if the
        # old app is still alive (e.g. a session started during installation).
        result = subprocess.run(
            [sys.executable, "-I", "-B", script_path, "apply", version, str(work)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
        if result.returncode != 0:
            raise RuntimeError("安装未完成，请保存工作并关闭其他对话框后重试。")
    else:
        try:
            apply(version, work, action == "apply-closed")
        finally:
            shutil.rmtree(work, ignore_errors=True)

if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (RuntimeError, ValueError, OSError, KeyError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        message = str(error) if isinstance(error, (RuntimeError, ValueError)) else "网络、构建工具或更新包不可用，请重试"
        print("ERROR " + message[:180], flush=True)
        sys.exit(1)
