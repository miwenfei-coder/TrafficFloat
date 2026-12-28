"""Private snapshot for FLOW. Agent remains the sole sampler."""
import fcntl,json,os,re,stat,subprocess,time

def swap():
    try:
        raw=subprocess.check_output(['/usr/sbin/sysctl','-n','vm.swapusage'],timeout=3,
            env={'LC_ALL':'C'},stderr=subprocess.DEVNULL,text=True)
        match=re.search(r'used\s*=\s*([\d.]+)([KMGTP])',raw)
        if match:return round(float(match[1])*1024**('KMGTP'.index(match[2])-2),3)
    except (ValueError,OSError,subprocess.SubprocessError):pass
    return None

def export(root,now,readings,messages,monitor=None,swap_value=...):
    level,ram,procs=readings
    top=None if procs is None else [
        dict(pid=int(k.split('@')[0]),name=v[1],gib=round(v[0],3))
        for k,v in sorted(procs.items(),key=lambda row:-row[1][0])[:3]]
    frame=dict(at=now,level=level,ramGiB=ram,swapGiB=swap() if swap_value is ... else swap_value,top=top,alerts=messages[:6],monitor=monitor)
    tmp=root/'flow.new'
    with os.fdopen(os.open(tmp,os.O_CREAT|os.O_WRONLY|os.O_NOFOLLOW|os.O_NONBLOCK,0o600),'w') as f:
        st=os.fstat(f.fileno())
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode&0o077 or st.st_nlink!=1:
            raise ValueError()
        f.truncate(0)
        json.dump(frame,f,ensure_ascii=False,allow_nan=False)
    os.replace(tmp,root/'flow.json')

def claim(root,now):
    fd=os.open(root/'local.claim',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW|os.O_NONBLOCK,0o600)
    with os.fdopen(fd,'r+b') as f:
        st=os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.getuid() or st.st_mode&0o077 or st.st_nlink!=1:
            raise ValueError()
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if int(f.read(32) or b'0')>=now:return False
        f.seek(0);f.write(str(now).encode());f.truncate()
        return True

def deliver(root,now,readings,messages,notify,monitor=None,swap_value=...):
    try:
        export(root,now,readings,messages,monitor,swap_value)
        if not messages:return
        time.sleep(5)
        if (root/'paused').exists():return
        try:
            if not claim(root,now):return
        except BlockingIOError:return
    except (OSError,ValueError,TypeError):pass
    notify(messages)
