"""Install FLOW's optional per-user watcher, or choose an existing SSH alias."""
import argparse
import os
import plistlib
import re
import stat
import subprocess
import tempfile
from pathlib import Path

LABEL = 'local.trafficfloat.memory'
ROOT = Path.home()/'.local/state/flow-memory'
PLIST = Path.home()/'Library/LaunchAgents'/(LABEL+'.plist')
DOMAIN = 'gui/'+str(os.getuid())
HERE = Path(__file__).resolve().parent

def private_dir():
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    st = ROOT.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        raise SystemExit('Unsafe state directory')

def save(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
    os.replace(f.name, path)

def launch(*args, check=True):
    return subprocess.run(['/bin/launchctl', *args], check=check, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, timeout=15).returncode

def job():
    return dict(Label=LABEL, ProgramArguments=['/usr/bin/python3','-IB',str(ROOT/'memory_watch.py'),'--agent'],
                RunAtLoad=True, StartInterval=30, ProcessType='Background',
                StandardOutPath='/dev/null', StandardErrorPath='/dev/null')

def set_peer(alias):
    if alias and not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,127}', alias):
        raise SystemExit('Use a trusted SSH alias, not a command or URL.')
    save(ROOT/'peer',alias.encode('ascii'))

def main():
    os.umask(0o077)
    parser=argparse.ArgumentParser()
    parser.add_argument('action',choices=['install','peer','local','uninstall'])
    parser.add_argument('alias',nargs='?')
    args=parser.parse_args()
    if (args.action=='peer') != bool(args.alias):parser.error('Only peer takes an SSH alias')
    private_dir()
    if args.action in ('peer','local'):
        if not (ROOT/'enabled').exists():parser.error('Install the watcher first')
        set_peer(args.alias or '')
    elif args.action=='install':
        PLIST.parent.mkdir(parents=True,exist_ok=True)
        if PLIST.is_symlink() or PLIST.exists() or launch('print',DOMAIN+'/'+LABEL,check=False)==0:
            raise SystemExit('Already installed. Uninstall before replacing.')
        for name in ('memory_watch.py','flow_export.py'):
            save(ROOT/name,(HERE/name).read_bytes())
        set_peer('')
        with PLIST.open('xb') as f:plistlib.dump(job(),f)
        launch('bootstrap',DOMAIN,str(PLIST))
        save(ROOT/'enabled',b'1')
    else:
        if PLIST.is_symlink() or not PLIST.is_file() or plistlib.loads(PLIST.read_bytes())!=job():
            raise SystemExit('No matching FLOW installation')
        if launch('print',DOMAIN+'/'+LABEL,check=False)==0:
            launch('bootout',DOMAIN+'/'+LABEL)
        trash=Path.home()/'.Trash'
        archive=Path(tempfile.mkdtemp(prefix='FLOW-memory-',dir=trash))
        PLIST.rename(archive/PLIST.name)
        ROOT.rename(archive/ROOT.name)
    print('Done. Reopen FLOW.')
if __name__=='__main__':main()
