#!/usr/bin/env python3
"""User-scoped signing identity for locally built XTools. Never changes trust settings."""
import argparse
import fcntl
import hmac
import json
import os
import pathlib
import re
import secrets
import shlex
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path.home() / "Library/Application Support/XTools/Signing"
CHAIN = ROOT / "local-signing.keychain-db"
CONFIG = ROOT / "identity.json"
SERVICE = "local.xtools.build.signing"
ACCOUNT = "dedicated-keychain"
SECURITY = "/usr/bin/security"


def command(args, *, data=None, env=None, required=True):
    result = subprocess.run([str(a) for a in args], input=data, capture_output=True, env=env)
    if required and result.returncode:
        # Never include command-line arguments, input, or keychain data in diagnostics.
        raise RuntimeError(pathlib.Path(args[0]).name + " failed (exit " + str(result.returncode) + ")")
    return result


def private_security(args):
    # Interactive command input keeps random wrapping/unlock secrets out of process arguments.
    text = shlex.join([str(a) for a in args]) + "\n"
    command([SECURITY, "-i"], data=text.encode())


def login_keychain():
    path = command([SECURITY, "default-keychain", "-d", "user"]).stdout.decode().strip().strip('"')
    if not path or not pathlib.Path(path).exists():
        raise RuntimeError("未找到用户登录钥匙串。")
    return path


def secret(login):
    p = command([SECURITY, "find-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w", login], required=False)
    return p.stdout.decode().strip() if p.returncode == 0 else None


def prepare():
    if not CONFIG.is_file() or not CHAIN.is_file():
        raise RuntimeError("本机专用签名尚未配置。")
    config = json.loads(CONFIG.read_text())
    identity = config["fingerprint"]
    if not re.fullmatch(r"[A-Fa-f0-9]{40}", identity):
        raise RuntimeError("签名证书指纹无效。")
    credential_chain = config.get("unlockCredentialKeychain") or login_keychain()
    password = secret(credential_chain)
    if not password:
        raise RuntimeError("请先解锁登录钥匙串，无法取得专用钥匙串的解锁凭据。")
    private_security(["unlock-keychain", "-p", password, CHAIN])
    return identity


def verify_pair(identity):
    # The system generates the designated requirement from the real certificate.
    with tempfile.TemporaryDirectory() as tmp:
        folder = pathlib.Path(tmp)
        requirement = None
        hashes = set()
        for i in (1, 2, 3):
            src = folder / "sample.c"
            obj = folder / ("fixture-" + str(i))
            src.write_text("int main(void) { return " + str(i) + "; }\n")
            command(["/usr/bin/xcrun", "clang", src, "-o", obj])
            command(["/usr/bin/codesign", "--force", "--keychain", CHAIN, "--sign", identity,
                     "--identifier", "local.xtools.signing-continuity-test", obj])
            command(["/usr/bin/codesign", "--verify", "--strict", obj])
            inspection = command(["/usr/bin/codesign", "-dvvv", obj]).stderr.decode()
            hashes.add(re.search(r"^CDHash=(.+)$", inspection, re.M)[1])
            result = command(["/usr/bin/codesign", "-d", "-r-", obj])
            req = re.search(r"^designated => (.+)$", (result.stdout + result.stderr).decode(), re.M)[1]
            if identity.lower() not in req.lower() or "certificate leaf" not in req:
                raise RuntimeError("系统生成的签名要求未绑定专用证书。")
            if requirement is None: requirement = req
            if req != requirement: raise RuntimeError("不同构建生成了不同的签名身份。")
            command(["/usr/bin/codesign", "--verify", "-R", "=" + requirement, obj])
        if len(hashes) != 3: raise RuntimeError("测试需要三个不同的构建。")
        command(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier",
                 "local.xtools.signing-continuity-test", obj])
        if command(["/usr/bin/codesign", "--verify", "-R", "=" + requirement, obj], required=False).returncode == 0:
            raise RuntimeError("其他签名错误通过了身份复核。")


def create():
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (ROOT / ".setup.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if CONFIG.is_file():
            verify_pair(prepare()); return
        login = login_keychain()
        if CHAIN.exists() or secret(login):
            raise RuntimeError("发现未配对的旧签名材料，已保留原件。")
        openssl = shutil.which("openssl")
        if not openssl: raise RuntimeError("需要 OpenSSL 创建本机专用签名。")
        password = secrets.token_hex(32)
        wrapping = secrets.token_hex(32)
        created_secret = False
        try:
            with tempfile.TemporaryDirectory() as tmp:
                d = pathlib.Path(tmp)
                cn = "XTools Local Code Signing " + secrets.token_hex(4)
                spec = d / "cert.cnf"
                spec.write_text("[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=usage\n[dn]\nCN="+cn+
                                "\n[usage]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n")
                command([openssl,"req","-x509","-newkey","rsa:3072","-nodes","-sha256","-days","3650","-config",spec,
                         "-keyout",d/"private.pem","-out",d/"certificate.pem"])
                ver = command([openssl,"version"]).stdout
                legacy = ["-legacy"] if ver.startswith(b"OpenSSL 3") else []
                command([openssl,"pkcs12","-export",*legacy,"-inkey",d/"private.pem","-in",d/"certificate.pem",
                         "-out",d/"identity.p12","-passout","stdin"], data=(wrapping+"\n").encode())
                identity = command([openssl,"x509","-in",d/"certificate.pem","-noout","-fingerprint","-sha1"]).stdout.decode().split("=")[-1].strip().replace(":","")
                private_security(["create-keychain","-p",password,CHAIN])
                if not CHAIN.exists(): raise RuntimeError("创建专用钥匙串失败。")
                private_security(["unlock-keychain","-p",password,CHAIN])
                private_security(["import",d/"identity.p12","-k",CHAIN,"-P",wrapping,"-x","-T","/usr/bin/codesign"])
                private_security(["set-key-partition-list","-S","apple-tool:,apple:","-s","-k",password,CHAIN])
                verify_pair(identity)
                private_security(["add-generic-password","-s",SERVICE,"-a",ACCOUNT,"-w",password,"-T",SECURITY,login])
                created_secret = True
                if not hmac.compare_digest(secret(login) or "", password): raise RuntimeError("未能保存专用钥匙串的解锁凭据。")
                new = ROOT / ".identity.new"
                new.write_text(json.dumps({"fingerprint":identity, "certificate":cn, "unlockCredentialKeychain":login},indent=2)+"\n")
                new.replace(CONFIG)
        except Exception:
            if not CONFIG.exists():
                if CHAIN.exists(): command([SECURITY,"delete-keychain",CHAIN],required=False)
                if created_secret: command([SECURITY,"delete-generic-password","-s",SERVICE,"-a",ACCOUNT,login],required=False)
            raise


if __name__ == "__main__":
    os.umask(0o077)
    parser=argparse.ArgumentParser()
    parser.add_argument("action", choices=["setup","prepare","verify"])
    action=parser.parse_args().action
    try:
        if action == "setup":
            create()
            print("本机 XTools 签名已配置，三份不同构建通过系统指定要求校验。")
        elif action == "prepare": print(prepare())
        else: verify_pair(prepare()); print("三个不同构建的签名身份一致；不同签名按预期被拒绝。")
    except Exception as error:
        raise SystemExit(str(error))
