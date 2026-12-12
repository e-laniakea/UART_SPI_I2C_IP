"""Capture UVM traces used by the independent 50 MHz hardware check."""
import datetime as dt,csv,hashlib,os,re,json,shutil,subprocess,sys,tempfile
from pathlib import Path
IP=Path(__file__).resolve().parents[1]
TB=IP/'tb/rev4'
os.environ['PATH']=r'C:\modeltech64_10.5\win64;C:\Qt\Tools\mingw730_64\bin;'+os.environ['PATH']
uvm=Path(shutil.which('vlog')).parents[1]/'verilog_src/uvm-1.2/src'
def sha(f):return hashlib.sha256(f.read_bytes()).hexdigest()
def run(mode,old=False):
    if mode not in ('uart','mix'):raise ValueError(mode)
    n=360 if mode=='uart' else 100
    base=IP/'build/traces'
    base.mkdir(exist_ok=True,parents=True)
    w=Path(tempfile.mkdtemp(prefix=mode+'_',dir=base))
    print(w,flush=True)
    rtl=sorted((IP/'rtl/common').glob('*.v'))+sorted((IP/'rtl'/('uart' if mode=='uart' else 'i2c')).glob('*.v'))
    device=TB/(mode+'_device.v')
    sv=TB/'traces.sv'
    files=rtl+[device,sv,TB/('uart_tasks.svh' if mode=='uart' else 'async_tasks.svh'),Path(__file__)]
    hashes=lambda:{x.relative_to(IP).as_posix():sha(x) for x in files}
    src=hashes()
    def cmd(*args,log='compile.log'):
        with (w/log).open('ab') as f:
            code=subprocess.call([a.as_posix() if isinstance(a,Path) else a for a in args],cwd=w,stdout=f,stderr=subprocess.STDOUT,timeout=300)
        if code:raise RuntimeError((w/log).read_text(errors='replace')[-1150:])
    cmd('vlib','work')
    cmd('vlog','-work','work','+cover=sbcf',*rtl,device)
    cmd('vlog','-sv','-work','work','+define+UVM_NO_DPI',*(['+define+MIX'] if mode=='mix' else []),
        '+incdir+'+uvm.as_posix(),'+incdir+'+TB.as_posix(),uvm/'uvm_pkg.sv',sv)
    cmd('vsim','-c','-coverage','work.serial_trace_tb','-l','simulation.log','-do',
        'coverage save -onexit cases.ucdb; run -all; quit -f',log='vsim.txt')
    log=(w/'simulation.log').read_text(errors='replace')
    rows=[]
    for id_,fields in re.findall(r'^# EDGE_CASE (\d+) (.*)$',log,re.M):
        rows.append(dict(id=mode.upper()+'-%03d'%int(id_),ordinal=int(id_),**dict(k.split('=') for k in fields.split())))
    bad=[r for r in rows if int(r['errors'])]
    print(len(rows),'rows',len(bad),'failed',bad[:1],flush=True)
    if ('EDGE_COMPLETE rows=%d failed=%d'%(n,len(bad)) not in log or 'Errors: 0, Warnings: 0' not in log
        or [r['ordinal'] for r in rows]!=list(range(n)) or re.findall(r'UVM_ERROR\s*:\s*(\d+)',log)!=[str(len(bad))]
        or re.findall(r'UVM_FATAL\s*:\s*(\d+)',log)!=['0'] or bool(bad)!=old):
        raise RuntimeError(log[-750:])
    cmd('vcover','report','-cvg','-details','cases.ucdb',log='bins.txt')
    if not re.search(r'covered/total bins:\s+%d\s+%d\b'%(n,n),(w/'bins.txt').read_text(errors='replace')):
        raise ValueError('functional bins')
    if src!=hashes():raise ValueError('source changed')
    dest=IP/'results/rev4'/(mode+('_old' if old else ''))
    dest.mkdir(parents=True,exist_ok=True)
    with (dest/'cases.csv').open('w',encoding='utf-8-sig',newline='') as f:
        out=csv.DictWriter(f,fieldnames=list(rows[0]))
        out.writeheader();out.writerows(rows)
    names=['cases.csv','simulation.log','compile.log','bins.txt']
    if not old:names.append('events.txt')
    for f in names[1:]:shutil.copyfile(w/f,dest/f)
    data=dict(time=dt.datetime.now().astimezone().isoformat(),mode=mode,before=old,sources=src,errors=len(bad),
              files={k:sha(dest/k) for k in names},cycles=sum(int(r['cycles']) for r in rows),count=n)
    (dest/'summary.json').write_text(json.dumps(data,indent=2))
    print('TRACE',mode,data['cycles'],len(rows),len(bad))
if __name__=='__main__':run(sys.argv[1],'--legacy' in sys.argv)
