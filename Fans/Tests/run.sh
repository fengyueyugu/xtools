#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/XTools Fan Test.app"
mkdir -p "$bundle/Contents"
cp App/Info.plist "$bundle/Contents/Info.plist"
Fans/build.sh "$bundle"
xcrun clang -std=gnu11 -O2 -Wall -Wextra -Werror -fobjc-arc Fans/Tests/control.m Fans/Hardware/policy.c \
  -framework Foundation -framework IOKit -o "$tmp/policy-test"
"$tmp/policy-test"
python3 - "$bundle" "$tmp" <<'PY'
import hashlib, json, os, plistlib, re, subprocess, sys, textwrap
from pathlib import Path
bundle, temp = map(Path, sys.argv[1:])
helper = bundle/'Contents/Helpers/XToolsFan'
pin = plistlib.loads((bundle/'Contents/Info.plist').read_bytes())['XToolsFanSHA256']
assert pin == hashlib.sha256(helper.read_bytes()).hexdigest()
source = Path('Fans/FanController.swift').read_text()
shell = textwrap.dedent(re.search(r'launcher = #"""\n(.*?)\n    """#',source,re.S).group(1))
# Exercise the privileged staging script using a test-owned directory and UID.
base = temp/'snapshots'
shell = shell.replace('/private/var/run/local.xtools.fan-snapshots', str(base)).replace('= 0:700', '= '+str(os.geteuid())+':700')
base.mkdir(mode=0o700)
old = base/'lease.OLD12345'; old.mkdir(mode=0o700); (old/'fan').write_bytes(b'stale'); os.utime(old,(100,100))
new = base/'lease.NEW12345'; new.mkdir(mode=0o700); (new/'fan').write_bytes(b'active')
scpt = textwrap.dedent(re.search(r'administratorRequest = """\n(.*?)\n    """',source,re.S).group(1))
# Compile the real authorization request without executing it or opening a credentials dialog.
subprocess.run(['osacompile','-o',str(temp/'request.scpt'),'-e',scpt],check=True)
bad = subprocess.run(['/bin/sh','-c',shell,'xtools-fan',str(helper),'0'*64,'read'],capture_output=True)
assert bad.returncode and '校验失败' in bad.stderr.decode()
assert not old.exists() and (new/'fan').read_bytes() == b'active'
assert list(base.iterdir()) == [new]
# Validate actual argument transport as the current user. Only the read command is passed.
plain = scpt.replace(' with administrator privileges with prompt "XTools 需要授权以调整风扇，结束时将恢复系统自动控制。"','')
result = subprocess.run(['/usr/bin/osascript','-e',plain,shell,str(helper),pin,'read'],capture_output=True)
if result.returncode:
    assert 'AppleSMC' in result.stderr.decode() or '风扇数据' in result.stderr.decode(), result.stderr
else:
    data = json.loads(result.stdout)
    assert 0 <= len(data['fans']) <= 8
    assert 'temperature' in data
    if data['temperature'] is not None:
        assert data['sensorCount'] > 0 and 5 <= data['temperature'] <= 125
    monitor = subprocess.Popen([str(helper),'monitor'],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
    assert len(json.loads(monitor.stdout.readline())['fans']) == len(data['fans'])
    monitor.stdin.close(); assert monitor.wait(timeout=3) == 0
    print('Hardware read-only sample:', data)
if os.geteuid() != 0:
    denied = subprocess.run([str(helper),'boost','0','0','10',str(os.getpid())],capture_output=True)
    assert denied.returncode and '管理员授权' in denied.stderr.decode()
assert subprocess.run([str(helper),'boost','-1','0','2000','1'],capture_output=True).returncode
print('Fan packaging, authorization script, digest tamper rejection, input bounds and stream cleanup passed')
PY
xcrun swiftc -swift-version 5 -warnings-as-errors Fans/FanTemperature.swift Fans/FanReceipt.swift Fans/FanController.swift Fans/Tests/Receipt/main.swift -o "$tmp/check-receipt"
"$tmp/check-receipt"
