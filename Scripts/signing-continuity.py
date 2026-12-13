#!/usr/bin/env python3
"""Compare the OS-generated designated requirements of two real app bundles."""
import argparse
import pathlib
import re
import subprocess
import sys


def code(*args, check=True):
    return subprocess.run(["/usr/bin/codesign", *map(str,args)], capture_output=True, text=True, check=check)


def requirement(bundle):
    code("--verify", "--strict", "--deep", bundle)
    result = code("-d", "-r-", bundle)
    match = re.search(r"^(?:#\s*)?designated => (.+)$", result.stdout + result.stderr, re.M)
    if not match:
        raise ValueError("无法读取指定签名要求")
    return match.group(1)


def compare(old, new, migration=False):
    components = ["", "Contents/PlugIns/XToolsFinder.appex", "Contents/Helpers/XToolsTouch",
                  "Contents/Helpers/XToolsFan", "Contents/Helpers/XToolsFanService"]
    for relative in components:
        a,b=old/relative,new/relative
        if relative and not a.exists(): continue
        req=requirement(a)
        if not b.exists(): raise ValueError("候选包缺少组件 " + relative)
        requirement(b)
        if code("--verify", "--strict", "-R", "="+req, b, check=False).returncode:
            if migration and req.startswith("cdhash "):
                print((relative or "XTools") + "：旧版本为按构建绑定的临时签名，此次需要迁移。")
                continue
            raise ValueError("候选包未满足旧版身份要求 " + (relative or "XTools"))
        print((relative or "XTools") + "：系统签名要求匹配")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--allow-adhoc-migration", action="store_true")
    parser.add_argument("old", type=pathlib.Path)
    parser.add_argument("new", type=pathlib.Path)
    args = parser.parse_args()
    try: compare(args.old,args.new,args.allow_adhoc_migration)
    except (ValueError,subprocess.CalledProcessError) as err: sys.exit(str(err))
