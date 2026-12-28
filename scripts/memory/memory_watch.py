"""Local, alert-only memory monitor. No action without explicit --agent."""
import json, os, re, stat, subprocess, sys, time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))

ROOT = Path.home()/'.local/state/flow-memory'
G = 1024**3
COOL = 1800

def command(*args):
    return subprocess.check_output(args, text=True, errors='replace', timeout=min(4,max(.01,_deadline-time.monotonic())) if _deadline else 4,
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
    global _stage
    _stage='ps-before'
    before=identities()
    _stage='top'
    rows=command('/usr/bin/top','-l','1','-n','64','-o','mem','-stats','pid,mem')
    _stage='ps-after'
    after=identities()
    _stage='parse'
    out={}
    for row in rows.splitlines():
        parts=row.split()
        if len(parts)!=2 or not parts[0].isdigit(): continue
        pid,raw=parts
        if pid not in before or before[pid]!=after.get(pid):continue
        start,name=before[pid]
        if pid=="0":continue
        name=re.sub(r'[^\w .()+-]','',name)[:24] or '进程'
        out[pid+'@'+start]=(gib(raw),name)
    if not out:raise ValueError()
    return out

_deadline = None
_stage = 'sample'

def diagnostic(stage, started, kind, attempt):
    # Never persist command output, exception text, process names, IDs or paths.
    if stage not in {'pressure','ram','ps-before','top','ps-after','parse','sample','delivery','swap'}:stage='sample'
    if kind not in {'timeout','exit','invalid','io','retry-ok','budget','missing'}:kind='invalid'
    row = {'at':int(time.time()), 'stage':stage, 'ms':int(1000*(time.monotonic()-started)),
           'type':kind, 'attempt':attempt}
    try:
        st=ROOT.lstat()
        if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode&0o077:return
        path=ROOT/'diagnostics.jsonl'
        fd=os.open(path,os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW|os.O_NONBLOCK,0o600)
        with os.fdopen(fd,'r+b') as f:
            st=os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.getuid() or st.st_nlink!=1 or st.st_mode&0o077:return
            f.seek(max(0,st.st_size-32000))
            lines=f.read().splitlines()
            if st.st_size>32000:lines=lines[1:]
            lines=lines[-127:]+[json.dumps(row,separators=(',',':')).encode()]
            f.seek(0);f.write(b'\n'.join(lines)+b'\n');f.truncate()
    except OSError:pass

def retry(stage,fn):
    global _stage
    for attempt in (1,2):
        started=time.monotonic()
        _stage=stage
        if _deadline is not None and started>=_deadline:
            diagnostic(stage,started,'budget',attempt)
            return None
        try:
            value=fn()
            if not value:raise ValueError()
            if attempt==2:diagnostic(stage,started,'retry-ok',attempt)
            return value
        except (ValueError,OSError,subprocess.SubprocessError) as exc:
            kind=('timeout' if isinstance(exc,subprocess.TimeoutExpired) else
                  'exit' if isinstance(exc,subprocess.CalledProcessError) else
                  'io' if isinstance(exc,OSError) else 'invalid')
            diagnostic(_stage,started,kind,attempt)
            if attempt==1:time.sleep(.15)
    return None

def sample():
    global _deadline
    def pressure():
        v=int(command('/usr/sbin/sysctl','-n','kern.memorystatus_vm_pressure_level'))
        return v if v in (1,2,4) else None
    def physical():
        v=int(command('/usr/sbin/sysctl','-n','hw.memsize'))/G
        return v if v>0 else None
    _deadline=time.monotonic()+12
    try:
        level=retry('pressure',pressure)
        ram=retry('ram',physical)
        procs=retry('sample',processes)
        return level,ram,procs
    finally:_deadline=None

def evaluate(old,now,level,ram,procs,swap_ok=True):
    contiguous=20<=now-old.get('at',-1000)<=50
    prev=old if contiguous else {}
    notices=[]
    def event(state,severity,msg):
        last=state.get('sent',0)
        if severity and (severity>state.get('severity',0) or now-last>=COOL):
            notices.append((severity,msg))
            last=now
        return {'severity':severity,'sent':last} if severity else {}
    bad=not swap_ok or level not in (1,2,4) or not procs or not ram
    errors=prev.get('errors',0)+1 if bad else 0
    state={'at':now,'errors':errors,'items':{}}
    # An incident survives gaps; only matching, adjacent samples count toward recovery.
    fault=bool(old.get('error',{}).get('severity'))
    good=prev.get('good',0)+1 if fault and not bad else 0
    state['good']=good
    recovered=fault and good>=2
    if recovered:notices.append((1,'监控采样已恢复'))
    if errors>=3 and not fault:
        state['error']=event({},1,'连续三次采样不完整，请检查本机内存监控')
    else:
        state['error']=old.get('error',{}) if fault and not recovered else {}
    state['monitor']=('recovered' if recovered else 'recovering' if good else
                      'fault' if state['error'] else 'partial' if bad else 'ok')
    peak=max((procs or {}).items(),key=lambda x:x[1][0],default=None)
    def label(key,val):
        return f'{val[1]}（PID {key.split("@")[0]}）占用 {val[0]:.1f} GiB'
    warning=prev.get('warning',0)+1 if level in (2,4) else 0
    state['warning']=warning
    severity=4 if level==4 else 2 if warning>=2 else 0
    msg='内存压力'+('严重' if level==4 else '持续偏高')
    if peak:msg+='，当前最大为 '+label(*peak)
    previous=old.get('pressure',{})
    normal=prev.get('normal',0)+1 if level==1 and previous.get('severity') else 0
    state['normal']=normal
    if normal>=2:
        notices.append((1,'内存压力已恢复'))
        state['pressure']={}
    elif severity:
        state['pressure']=event({} if level==4 and prev.get('normal') else previous,severity,msg)
    else:
        state['pressure']=previous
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
    ordered=[text for _,text in sorted(notices,key=lambda x:-x[0])]
    system=[t for t in ordered if t.startswith(('内存压力','监控采样','连续三次'))]
    usage=[t for t in ordered if t not in system]
    return state,system+usage[:3]

def notify(messages):
    if not messages:return
    body='\n'.join(messages[:6])
    title=('内存压力预警' if any(t.startswith(('内存压力严重','内存压力持续')) for t in messages)
           else '监控异常' if any('采样不完整' in t for t in messages)
           else '恢复通知' if all('已恢复' in t for t in messages) else '内存占用预警')
    subprocess.run(['/usr/bin/osascript','-e','on run argv','-e',
        'display notification (item 1 of argv) with title (item 2 of argv)',
        '-e','end run','--',body,'FLOW · '+title],check=True,timeout=4,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)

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
    if not all(isinstance(old.get(k,{}),dict) for k in ('pressure','error','items')):old={}
    readings=sample()
    from flow_export import swap
    def swap_sample():
        v=swap()
        return (v,) if v is not None else None
    swap_value=retry('swap',swap_sample)
    now=int(time.time())
    try:state,msg=evaluate(old,now,*readings,swap_ok=swap_value is not None)
    except (TypeError,ValueError,AttributeError,IndexError):state,msg=evaluate({},now,*readings,swap_ok=swap_value is not None)
    if (ROOT/'paused').exists():return 0
    from flow_export import deliver
    local_failed=False
    start=time.monotonic()
    try:deliver(ROOT,now,readings,msg,notify,state['monitor'],swap_value[0] if swap_value else None)
    except (OSError,subprocess.SubprocessError):
        diagnostic('delivery',start,'io',1)
        local_failed=True
    tmp=ROOT/'state.new'
    with os.fdopen(os.open(tmp,os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600),'w') as f:
        json.dump(state,f,separators=(',',':'))
    os.replace(tmp,file)
    return int(local_failed)

if __name__=='__main__':
    if sys.argv[1:]==['--agent']:sys.exit(agent())
    if sys.argv[1:]==['--sample']:
        t=time.monotonic()
        level,ram,p=sample()
        print('pressure',level,'RAM GiB',ram,'count',len(p or {}),'peak GiB',max([v[0] for v in (p or {}).values()] or [0]),'elapsed',round(time.monotonic()-t,3))
    else:sys.exit(2)
