#!/usr/bin/env python3
"""Build and install local XTools v1 web plugins with the Python 3 standard library."""
import argparse
import base64
import fcntl
import hashlib
from html.parser import HTMLParser
import io
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
import zipfile
import zlib


ROOT = Path.home() / "Library/Application Support/XTools"
PLUGINS = ROOT / "Plugins"
STATE = ROOT / "PluginState"
LIMIT = 8 * 1024 * 1024
MAX_FILES = 128
CAPS = {"storage.local", "notifications.weekly"}
KEYS = {"schemaVersion", "apiVersion", "id", "version", "name", "sidebar", "entry", "capabilities"}
ID = r"[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*)+"
VERSION = r"(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}"
EXT = {"js","css","json","png","jpg","jpeg","webp","gif","woff","woff2"}


def require(value, message):
    if not value:
        raise ValueError(message)


def unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "JSON 存在重复字段")
    return result


def identifier(value):
    require(isinstance(value,str) and len(value) <= 64 and re.fullmatch(ID,value), "请使用稳定的小写插件 ID，例如 my.class-bell")
    return value


def manifest_for(raw):
    require(len(raw) <= 16384, "清单超过 16 KiB")
    m = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    require(type(m) is dict and set(m) == KEYS, "manifest.json 字段不完整或有未知字段，请对照示例")
    for key in ("schemaVersion","apiVersion"):
        require(type(m[key]) is int and m[key] == 1, key + " 只支持整数 1")
    identifier(m["id"])
    name = m["name"]
    require(isinstance(name,str) and name == name.strip() and 1 <= len(name) <= 24 and
            not any(unicodedata.category(c) in {"Cc","Cf","Cs","Zl","Zp"} for c in name), "名称需为 1–24 个可见字符")
    require(isinstance(m["version"],str) and re.fullmatch(VERSION,m["version"]), "版本格式应为 1.0.0")
    require(m["entry"] == "index.html", "入口必须是 index.html")
    side = m["sidebar"]
    require(type(side) is dict and set(side) == {"icon"} and isinstance(side["icon"],str)
            and re.fullmatch(r"[a-z0-9.]{1,64}",side["icon"]), "sidebar.icon 应为 SF Symbol 名")
    caps = m["capabilities"]
    require(type(caps) is list and all(isinstance(c,str) and c in CAPS for c in caps)
            and len(caps) == len(set(caps)), "插件能力不支持或重复")
    return m


def check_path(path, seen):
    require(len(path) <= 160 and all(re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9._-]*",p) for p in path.split("/")),
            "不支持的插件文件路径，请使用英文、数字、点、下划线和短横线")
    require(path.lower() not in seen, "插件路径冲突：" + path)
    seen.add(path.lower())
    require(path in ("index.html","manifest.json") or
            ("." in path.rsplit("/",1)[-1] and path.rsplit(".",1)[-1] in EXT), "不支持的文件类型：" + path)


def read_file(path, limit):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        require(stat.S_ISREG(os.fstat(fd).st_mode), "仅接受普通文件")
        data = f.read(limit+1)
        require(len(data) <= limit, "插件超过体积限制")
        return data


def files_from(source):
    require(source.is_dir() and not source.is_symlink(), "请提供独立的页面资源目录")
    seen, files, size = set(), {}, 0
    for path in source.rglob("*"):
        require(not path.is_symlink(), "不能打包符号链接")
        if path.is_dir() or path.name == ".DS_Store":
            continue
        key = path.relative_to(source).as_posix()
        check_path(key, seen)
        require(len(files) < MAX_FILES, "文件数超过限制")
        data = read_file(path, LIMIT-size)
        size += len(data)
        files[key] = data
    return files


def archive_bytes(files):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as archive:
        for name in sorted(files):
            info = zipfile.ZipInfo(name)
            info.external_attr = (stat.S_IFREG | 0o600) << 16
            archive.writestr(info, files[name], compress_type=zipfile.ZIP_DEFLATED)
    return stream.getvalue()


def read_archive(data):
    files, seen, size = {}, set(), 0
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        require(len(archive.infolist()) <= MAX_FILES, "文件数超过限制")
        for entry in archive.infolist():
            name = entry.filename
            check_path(name, seen)
            require(entry.orig_filename == name and not entry.flag_bits & 1 and
                    stat.S_IFMT(entry.external_attr >> 16) in (0,stat.S_IFREG) and
                    entry.compress_type in (zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED), "不支持加密、链接或特殊文件")
            size += entry.file_size
            require(size <= LIMIT, "插件解包后超过 8 MiB")
            files[name] = archive.read(entry)
    return files


class EntryChecks(HTMLParser):
    """Catch common authoring errors. Runtime policy is enforced independently by WKWebView."""
    def __init__(self, files):
        super().__init__()
        self.files = files

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        require(not any(k.startswith("on") for k in fields), "请在外部 JS 中绑定事件，不能使用内联事件属性")
        require(tag not in ("base","iframe","object","embed"), "入口中不能使用 " + tag)
        if tag == "script":
            src = fields.get("src")
            require(src and src.removeprefix("./") in self.files and src.endswith(".js"),
                    "请使用包内独立的 .js 文件，检查脚本路径并移除内联脚本")
        if tag == "link" and "stylesheet" in (fields.get("rel") or "").lower().split():
            href = fields.get("href")
            require(href and href.removeprefix("./") in self.files and href.endswith(".css"), "请引用包内 .css 文件")


def payload(files):
    require("manifest.json" in files and files.get("index.html", b"").strip(), "请在根目录提供 manifest.json 与非空 index.html")
    m = manifest_for(files["manifest.json"])
    for k,v in files.items():
        if k.endswith((".html",".js",".css",".json")):
            v.decode("utf-8")
    page = EntryChecks(files)
    page.feed(files["index.html"].decode("utf-8"))
    page.close()
    assets = {k:base64.b64encode(v).decode("ascii") for k,v in files.items() if k != "manifest.json"}
    record = json.dumps(dict(manifest=m,files=assets), sort_keys=True, ensure_ascii=False, separators=(",",":")).encode("utf-8")
    return m, record


def private_folder(path):
    path.mkdir(mode=0o700,parents=True,exist_ok=True)
    require(not path.is_symlink() and path.is_dir() and path.stat().st_uid == os.getuid(), "插件存储位置不安全")


def publish(target, data, replace=False):
    if not replace and target.exists():
        require(read_file(target, len(data)) == data, "同名包内容不同，请提高版本号或更换输出位置")
        return
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".xt-", delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            if replace:
                os.replace(tmp, target)
            else:
                os.link(tmp, target)
        finally:
            if tmp.exists():
                tmp.unlink()


def version(m):
    return tuple(int(n) for n in m["version"].split("."))


def install(m, record, upgrade):
    for directory in (ROOT,PLUGINS,STATE):
        private_folder(directory)
    target = PLUGINS / (m["id"] + ".json")
    with os.fdopen(os.open(STATE/"install.lock",os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW,0o600),"r+b") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        existing = target.exists()
        if existing:
            old = read_file(target, LIMIT*2)
            if old == record:
                return
            require(upgrade, "同 ID 插件已安装。确认是同一来源的升级后提高版本号并使用 --upgrade")
            previous = json.loads(old)["manifest"]
            require(previous["id"] == m["id"] and version(m) > version(previous), "更新版本必须高于已安装版本")
            require(set(m["capabilities"]) == set(previous["capabilities"]), "升级时不能更改权限，请先在 XTools 中核对并移除原插件")
        publish(target, record, replace=existing)


def status(plugin_id):
    path = PLUGINS / (identifier(plugin_id)+".json")
    data = read_file(path, LIMIT*2)
    digest = hashlib.sha256(data).hexdigest()
    m = json.loads(data)["manifest"]
    require(m["id"] == plugin_id, "插件记录与文件名不一致")
    result = dict(id=plugin_id,name=m["name"],version=m["version"],digest=digest,
                  group="用户自定义",status="installed",record=str(path))
    try:
        catalog = json.loads(read_file(STATE/"catalog.json", 256*1024))
        pid = catalog["pid"]
        if type(pid) is int and 0 < pid < 2**31:
            os.kill(pid, 0)  # Existence check only. Never sends a termination signal.
            if catalog["active"].get(plugin_id) == digest:
                result["status"] = "registered"
            elif catalog.get("disabled",{}).get(plugin_id) == digest:
                result["status"] = "disabled"
    except (OSError,ValueError,KeyError,TypeError,AttributeError):
        pass
    return result


def wait_for_host(plugin_id, seconds):
    # Only the SDK embedded in the user's selected XTools may launch that bundle.
    kit = Path(__file__).resolve().parent
    app = kit.parent.parent.parent
    launch = (kit.name == "PluginKit" and kit.parent.name == "Resources" and
              kit.parent.parent.name == "Contents" and app.name == "XTools.app")
    start = time.monotonic()
    while True:
        report = status(plugin_id)
        elapsed = time.monotonic()-start
        if report["status"] != "installed" or elapsed >= seconds:
            return report
        if launch and elapsed > 1:
            launch = False
            subprocess.run(["/usr/bin/open","-gj",str(app)],check=False, timeout=5)
        time.sleep(0.15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action",required=True)
    pack = commands.add_parser("pack")
    pack.add_argument("source",type=Path)
    pack.add_argument("--output-dir",required=True,type=Path)
    pack.add_argument("--install",action="store_true")
    load = commands.add_parser("install")
    load.add_argument("package",type=Path)
    for cmd in (pack,load):
        cmd.add_argument("--wait",type=int,default=10,choices=range(0,61),metavar="0..60")
        cmd.add_argument("--upgrade",action="store_true")
    commands.add_parser("status").add_argument("id")
    args = parser.parse_args()
    if args.action == "status":
        return status(args.id)
    if args.action == "pack":
        source = args.source.expanduser()
        output = args.output_dir.expanduser().absolute()
        require(source.resolve() != output.resolve() and source.resolve() not in output.resolve().parents, "输出目录不能位于插件源码内")
        files = files_from(source)
        m, record = payload(files)
        data = archive_bytes(files)
        require(payload(read_archive(data)) == (m,record), "压缩包回读校验失败")
        output.mkdir(parents=True,exist_ok=True)
        package = output / (m["id"]+"-"+m["version"]+".xtplugin")
        publish(package, data)
        if not args.install:
            return dict(status="packed",id=m["id"],package=str(package))
    else:
        package = args.package.expanduser().absolute()
        require(package.suffix == ".xtplugin", "需要 .xtplugin 文件")
        m,record = payload(read_archive(read_file(package,LIMIT+1024*1024)))
    install(m, record, args.upgrade)
    result = wait_for_host(m["id"], args.wait)
    require(result["digest"] == hashlib.sha256(record).hexdigest(), "安装记录已被其他操作更改，请重新核对")
    return dict(result, package=str(package))


if __name__ == "__main__":
    try:
        print(json.dumps(main(),ensure_ascii=False))
    except (OSError,ValueError,KeyError,TypeError,zipfile.BadZipFile,zlib.error,RuntimeError,OverflowError,subprocess.SubprocessError) as e:
        sys.exit("XTools 插件处理失败 · " + str(e))
