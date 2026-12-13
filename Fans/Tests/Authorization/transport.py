"""Compile the admin request, then run its transport without administrator privileges."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap

assert os.getuid() == os.geteuid() != 0
source = Path('Fans/FanAuthorization.swift').read_text()
request = textwrap.dedent(re.search(r'administrationScript = """\n(.*?)\n    """', source, re.S).group(1))
with tempfile.TemporaryDirectory() as temp:
    subprocess.run(['osacompile', '-o', temp + '/request.scpt', '-e', request], check=True)
    plain = request.replace(' with administrator privileges with prompt reason', '')
    assert 'administrator privileges' not in plain and plain != request
    script = Path('Fans/Installer/manage.sh').read_text()
    # Round-trip the entire shell program (including quotes and newlines) as data.
    args = ['touchID', str(os.getuid()), 'a'*40, temp + "/user's app", 'b'*64, 'c'*64]
    result = subprocess.run(['osascript', '-e', plain, script, *args], capture_output=True, text=True)
    assert result.returncode and '安装风扇服务需要管理员授权' in result.stderr
    copy = subprocess.run(['osascript', '-e', plain, 'printf "%s" "$1"', script],
                          check=True, capture_output=True, text=True)
    assert copy.stdout.rstrip() == script.rstrip()
print("Fan installer: AppleScript compilation, argument transport and non-root rejection passed")
