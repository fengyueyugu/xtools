"""Check a built app without installing a daemon or requesting authentication."""
from pathlib import Path
import hashlib
import plistlib
import subprocess
import sys
import re

contents = Path(sys.argv[1]) / 'Contents'
info = plistlib.loads((contents / 'Info.plist').read_bytes())
for name, relative in [
    ('XToolsFanService', 'Helpers/XToolsFanService'),
    ('XToolsFan', 'Helpers/XToolsFan'),
    ('XToolsFanInstaller', 'Resources/XToolsFanInstaller.sh'),
]:
    component = contents / relative
    assert info[name+'SHA256'] == hashlib.sha256(component.read_bytes()).hexdigest()
    if relative.startswith('Helpers/'):
        subprocess.run(['codesign','--verify','--strict',component],check=True)
        details = subprocess.run(['codesign','-dvvv',component],check=True, capture_output=True,text=True).stderr
        assert int(re.search(r'flags=(0x[0-9a-f]+)', details)[1], 16) & 0x10000
        if name == 'XToolsFanService':
            assert 'CDHash=' + info[name+'CDHash'] in details.splitlines()
            assert len(info[name+'CDHash']) == 40
if (contents / 'MacOS/XTools').exists():
    details = subprocess.run(['codesign','-dvvv',contents.parent],check=True,capture_output=True,text=True).stderr
    assert int(re.search(r'flags=(0x[0-9a-f]+)', details)[1], 16) & 0x10000
    subprocess.run(['codesign','--verify','--deep','--strict',contents.parent],check=True)
print("Fan package: signed hashes, service pin and hardened runtime passed")
