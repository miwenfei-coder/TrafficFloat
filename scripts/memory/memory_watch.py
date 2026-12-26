"""Local, alert-only memory monitor. No action without explicit --agent."""
import json, os, re, stat, subprocess, sys, time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))

ROOT = Path.home()/'.local/state/flow-memory'
G = 1024**3
COOL = 1800

def command(*args):
    return subprocess.check_output(args, text=True, errors='replace', timeout=4,
        stderr=subprocess.DEVNULL, env={'PATH':'/usr/bin:/bin:/usr/sbin','LC_ALL':'C'})

def identities():
    result = {}
    for row in command('/bin/ps','-axo','pid=,lstart=,ucomm=').splitlines():
        fields = row.split(None,6)
        if len(fields)==7 and fields[0].isdigit():
            result[fields[0]] = (' '.join(fields[1:6]),fields[6].strip())
    if not result: raise ValueError()
    return result

def gib(raw):
    m = re.fullmatch(r'(\d+(?:\.\d+)?)([BKMGTP]?)[+-]?',raw)
    if not m: raise ValueError()
    return float(m[1])*1024**('BKMGTP'.index(m[2] or 'B')-3)

def processes():
    before=identities()
    rows=command('/usr/bin/top','-l','1','-n','64','-o','mem','-stats','pid,mem')
    after=identities()
    out={}
    for row in rows.splitlines():
        parts=row.split()
        if len(parts)!=2 or not parts[0].isdigit(): continue
        pid,raw=parts
        if pid not in before or before[pid]!=after.get(pid):continue
        start,name=before[pid]
        name=re.sub(r'[^\w .()+-]','',name)[:24] or '进程'
        out[pid+'@'+start]=(gib(raw),name)
    if not out:raise ValueError()
    return out

def sample():
    level=ram=procs=None
    try:
        level=int(command('/usr/sbin/sysctl','-n','kern.memorystatus_vm_pressure_level'))
        if level not in (1,2,4):level=None
    except (ValueError,OSError,subprocess.SubprocessError):pass
    try:
        ram=int(command('/usr/sbin/sysctl','-n','hw.memsize'))/G
        if ram<=0:ram=None
        procs=processes()
    except (ValueError,OSError,subprocess.SubprocessError):pass
    return level,ram,procs

def evaluate(old,now,level,ram,procs):
    contiguous=20<=now-old.get('at',-1000)<=50
    prev=old if contiguous else {}
    notices=[]
    def event(state,severity,msg):
        last=state.get('sent',0)
        if severity and (severity>state.get('severity',0) or now-last>=COOL):
            notices.append((severity,msg))
            last=now
        return {'severity':severity,'sent':last} if severity else {}
    bad=level is None or procs is None or not ram
    errors=prev.get('errors',0)+1 if bad else 0
    state={'at':now,'errors':errors,'items':{}}
    state['error']=event(prev.get('error',{}),int(errors>=3),'连续三次采样不完整，请检查本机内存监控')
    peak=max((procs or {}).items(),key=lambda x:x[1][0],default=None)
    def label(key,val):
        return f'{val[1]}（PID {key.split("@")[0]}）占用 {val[0]:.1f} GiB'
    warning=prev.get('warning',0)+1 if level in (2,4) else 0
    state['warning']=warning
    severity=4 if level==4 else 2 if warning>=2 else 0
    msg='内存压力'+('严重' if level==4 else '持续偏高')
    if peak:msg+='，当前最大为 '+label(*peak)
    state['pressure']=event(prev.get('pressure',{}),severity,msg)
    for key,val in (procs or {}).items():
        m=val[0]
        item=prev.get('items',{}).get(key,{})
        hist=item.get('h',[])
        rapid=m>=8 and any(50<=now-at<=75 and m-v>=2 for at,v in hist)
        sustained=m>=24 and bool(hist) and hist[-1][1]>=24
        sev=4 if ram and m>ram else 3 if sustained else 2 if rapid else 0
        reason={4:'超过物理内存',3:'持续占用至少 24 GiB',2:'约一分钟增长至少 2 GiB',0:''}[sev]
        # Keep a rapid-growth incident latched until the footprint falls below 8 GiB.
        if not sev and m>=8 and item.get('severity')==2:
            entry={'severity':2,'sent':item['sent']}
        else:
            entry=event(item,sev,label(key,val)+'，'+reason)
        entry['h']=(hist+[[now,m]])[-4:]
        state['items'][key]=entry
    return state,[msg for _,msg in sorted(notices,key=lambda x:-x[0])]

def notify(messages):
    if not messages:return
    body='\n'.join(messages[:3])
    if len(messages)>3:body+=f'\n另有 {len(messages)-3} 项异常'
    subprocess.run(['/usr/bin/osascript','-e','on run argv','-e',
        'display notification (item 1 of argv) with title "FLOW · Memory"',
        '-e','end run','--',body],check=True,timeout=4,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)

def agent():
    os.umask(0o077)
    ROOT.mkdir(mode=0o700,parents=True,exist_ok=True)
    st=ROOT.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode&0o077:return 1
    if (ROOT/'paused').exists():return 0
    file=ROOT/'state.json'
    old={}
    if file.is_symlink():return 1
    if file.exists() and file.stat().st_size<=65536:
        try:
            old=json.loads(file.read_bytes())
            if not isinstance(old,dict): old={}
        except ValueError:pass
    readings=sample()
    now=int(time.time())
    try:state,msg=evaluate(old,now,*readings)
    except (TypeError,ValueError,AttributeError,IndexError):state,msg=evaluate({},now,*readings)
    if (ROOT/'paused').exists():return 0
    from flow_export import deliver
    deliver(ROOT,now,readings,msg,notify)
    tmp=ROOT/'state.new'
    with os.fdopen(os.open(tmp,os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600),'w') as f:
        json.dump(state,f,separators=(',',':'))
    os.replace(tmp,file)
    return 0

if __name__=='__main__':
    if sys.argv[1:]==['--agent']:sys.exit(agent())
    if sys.argv[1:]==['--sample']:
        t=time.monotonic()
        level,ram,p=sample()
        print('pressure',level,'RAM GiB',ram,'count',len(p or {}),'peak GiB',max([v[0] for v in (p or {}).values()] or [0]),'elapsed',round(time.monotonic()-t,3))
    else:sys.exit(2)
