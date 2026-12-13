"""Exercise the production script with disposable paths and a fake launchd, never as root."""
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

assert os.getuid() == os.geteuid() != 0, 'Run installer tests as an unprivileged user'
source = (Path(__file__).resolve().parents[2] / 'Installer/manage.sh').read_text()
assert 'enable system' not in source and 'launchctl enable' not in source
uid, gid = str(os.getuid()), str(os.getgid())
label = 'local.xtools.fan.control'
cdhash = 'abcdef1234' * 4

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp).resolve()
    library = base / 'Library'
    helpers = library / 'PrivilegedHelperTools'
    daemons = library / 'LaunchDaemons'
    target = helpers / label
    plist = daemons / (label + '.plist')
    run = base / 'run'
    lock = run / 'local.xtools.fan.lock'
    loaded = base / 'loaded'
    failure = base / 'fail'
    calls = base / 'calls'
    client = base / """User's $(exit 123) 'XTools Fan'.app/Contents/Helpers"""
    for directory in (library, daemons, run, client):
        directory.mkdir(parents=True)
        directory.chmod(0o755)
    worker, service = client / 'XToolsFan', client / 'XToolsFanService'
    for path in (worker, service):
        shutil.copyfile('/usr/bin/true' if Path('/usr/bin/true').exists() else '/usr/bin/false', path)
        path.chmod(0o777)
        subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier', path.name, str(path)],
                       check=True, capture_output=True)
    old = (digest(worker), digest(service))
    mock = base / 'launchctl'
    mock.write_text(f'''#!/bin/sh
set -eu
cd "{base}"
echo "$@" >> calls
case "$*" in
    "print system/{label}")
        [ -e loaded ] || exit 113
        /bin/cat loaded ;;
    "bootstrap system {plist}")
        [ ! -e loaded ] || exit 92
        if [ -e fail ]; then /bin/rm fail; exit 91; fi
        [ ! -e disabled ] || exit 90
        printf '\\tpath = {plist}\\n\\tprogram = {target}/XToolsFanService\\n' >loaded ;;
    "bootout system {plist}")
        [ ! -e refuse ] || exit 89
        /bin/rm loaded ;;
    *) exit 99 ;;
esac
''')
    mock.chmod(0o700)
    script = source
    for literal, substitute in [
        ('root_uid=0', 'root_uid=' + uid), ('wheel_gid=0', 'wheel_gid=' + gid),
        ('root:wheel', uid + ':' + gid), ('/bin/launchctl', str(mock)),
        ('/private/var/run', str(run)), ('/Library', str(library))
    ]:
        assert literal in source, literal
        script = script.replace(literal, substitute)
    assert '/bin/launchctl' not in script
    subprocess.run(['/bin/sh', '-n', '-c', script], check=True)
    def invoke(mode='touchID', *, actor=uid, client_hash=cdhash, src=client, pins=old, ok=True):
        result = subprocess.run(['/bin/sh', '-c', script, 'xtools-fan-mode', mode,
                                 actor, client_hash, str(src), *pins],
                                env={'PATH':'/usr/bin:/bin:/usr/sbin:/sbin'}, capture_output=True, timeout=10)
        assert (result.returncode == 0) == ok, (mode, result.returncode, result.stderr.decode())
        if helpers.exists():
            assert all(x == target for x in helpers.iterdir()), list(helpers.iterdir())
        return result

    def check(mode, token=cdhash):
        data = plistlib.loads(plist.read_bytes())
        assert data['Label'] == label
        assert data['ProgramArguments'] == [str(target / 'XToolsFanService'), uid, token, mode]
        assert data['MachServices'] == {label:True}
        assert data['AbandonProcessGroup'] is True and data['ExitTimeOut'] == 15
        assert data['EnablePressuredExit'] is True
        assert not data.get('KeepAlive') and not data.get('RunAtLoad')
        for file, perm in [(plist,0o644),(target,0o755),(target/worker.name,0o700),(target/service.name,0o755)]:
            info = file.lstat()
            assert info.st_mode & 0o7777 == perm and info.st_uid == int(uid) and info.st_gid == int(gid), info
        for file in (worker, service):
            assert (target/file.name).stat().st_ino != file.stat().st_ino
        assert old == (digest(target/worker.name), digest(target/service.name))

    for kwargs in [dict(mode='remembered; exit 0'),dict(actor='0'),dict(actor='0501'),dict(actor='499'),
                   dict(client_hash='A'*40),dict(client_hash='a'*39+'\n'),
                   dict(pins=['f'*64,old[1]]),dict(pins=[old[0],'f'*64])]:
        invoke(ok=False, **kwargs)
    assert not loaded.exists() and not target.exists() and not plist.exists()
    alias = base / 'alias'
    alias.symlink_to(client, target_is_directory=True)
    invoke(src=alias, ok=False)
    worker.rename(client/'orig')
    worker.symlink_to(client/'orig')
    invoke(ok=False)
    worker.unlink()
    worker.write_bytes(b'untrusted data')
    invoke(pins=[digest(worker),old[1]],ok=False)
    worker.unlink()
    (client/'orig').rename(worker)
    failure.touch()
    invoke(ok=False)
    assert not failure.exists() and not target.exists() and not plist.exists()
    loaded.write_text('foreign service')
    invoke(ok=False)
    assert loaded.read_text() == 'foreign service'
    loaded.unlink()
    invoke()
    assert loaded.exists()
    check('touchID')
    with lock.open('rb') as busy:
        fcntl.flock(busy, fcntl.LOCK_EX | fcntl.LOCK_NB)
        invoke('administrator',ok=False)
    check('touchID')
    invoke('remembered',actor=str(int(uid)+1),ok=False)
    invoke('remembered',client_hash='e'*40)
    check('remembered', 'e'*40)
    failure.touch()
    invoke(ok=False)
    assert loaded.exists() and not failure.exists()
    check('remembered','e'*40)
    (base/'refuse').touch()
    invoke('administrator',ok=False)
    assert loaded.exists()
    (base/'refuse').unlink()
    binary = target / worker.name
    content = binary.read_bytes()
    binary.write_bytes(content + b'tamper')
    invoke('administrator',ok=False)
    binary.write_bytes(content)
    binary.chmod(0o722)
    invoke('administrator',ok=False)
    binary.chmod(0o700)
    (target/'extra').touch()
    invoke('administrator',ok=False)
    (target/'extra').unlink()
    saved = plist.read_bytes()
    plist.write_bytes(saved.replace(b'remembered',b'evil'))
    invoke('administrator',ok=False)
    plist.write_bytes(saved)
    other = base/'victim'
    other.write_text('protected')
    plist.unlink()
    plist.symlink_to(other)
    invoke('administrator',ok=False)
    assert other.read_text() == 'protected'
    plist.unlink()
    plist.write_bytes(saved)
    plist.chmod(0o644)
    loaded.unlink()
    (base/'disabled').touch()
    invoke(ok=False)
    check('remembered', 'e'*40)
    assert not loaded.exists()
    shutil.rmtree(client.parent.parent)
    invoke('administrator',src='',client_hash='',pins=['',''])
    invoke('administrator',src='',client_hash='',pins=['',''])
    assert not plist.exists() and not target.exists() and not loaded.exists()
    assert 'enable' not in calls.read_text()
    target.symlink_to(other)
    invoke('administrator',ok=False)
    assert target.is_symlink() and other.read_text() == 'protected'
print('Fan installer: unprivileged install/switch/rollback/disabled/removal and tamper checks passed.')
