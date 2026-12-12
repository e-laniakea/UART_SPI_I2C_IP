"""ModelSim trace to FPGA ROM. Check the exact length and mismatch count of every case."""
import csv,datetime,hashlib,json,os,re,subprocess,sys,time
from pathlib import Path
HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]
BITS={'uart':0x55415238,'mix':0x49324338}
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def read(p):return json.loads(p.read_text(encoding='utf8'))
def check(ok,why):
    if not ok:raise ValueError(why)
def ref(mode):return IP/'results/rev4'/mode
def plan(mode):
    with (ref(mode)/'cases.csv').open(encoding='utf-8-sig',newline='') as f:rows=list(csv.DictReader(f))
    check(len(rows)=={'uart':360,'mix':100}[mode] and all(int(r['ordinal'])==i and not int(r['errors'])
       and 10<int(r['cycles'])<65536 for i,r in enumerate(rows)),'bad plan')
    return rows
def sources(mode):
    dest=ref(mode)
    meta=read(dest/'summary.json')
    check(meta['mode']==mode and not meta['before'] and meta['errors']==0,'simulation')
    for name,h in meta['sources'].items():check(sha(IP/name)==h,name)
    for name,h in meta['files'].items():check(sha(dest/name)==h,name)
    files=[HERE/'trace.py',HERE/'trace_build.tcl',HERE/'edge_top.v',HERE/'test_rom.sv',IP/'demo/common/board.xdc',
           IP/'demo/common/demo_bridge.v',dest/'summary.json',*[dest/k for k in meta['files']]]
    return {**meta['sources'],**{p.relative_to(IP).as_posix():sha(p) for p in files}}
def pack(mode,out):
    rows=plan(mode)
    codes=[];rom={};total=0;ordinal=0;prev=None
    for line in (ref(mode)/'events.txt').read_text().splitlines():
        mark,n,step,*data=line.split()
        n,t=int(n),int(step)
        check(n==ordinal and mark in ['E','V'],'bad ordinal')
        if prev is not None:
            dt=t-prev[0]
            check(0<dt<=65536,'duration')
            word=((mark=='E')<<258)|((dt-1)<<242)|prev[1]
            codes.append(rom.setdefault(word,len(rom)))
            total+=dt
        else:check(t==0,'start')
        if mark=='E':
            check(t==int(rows[n]['cycles']) and prev is not None,'end')
            ordinal+=1;prev=None
        else:
            x,y=[int(v,16) for v in data]
            check(x<1<<96 and y<1<<146,'width')
            prev=t,(x<<146)|y
    check(ordinal==len(rows) and total==read(ref(mode)/'summary.json')['cycles'] and
          len(codes)+2<65536 and len(rom)<=8192,'incomplete or overflow')
    a=''.join('%04x\n'%v for v in codes+[0,0]).encode()
    b=''.join('%065x\n'%v for v in rom).encode()
    tag=int(hashlib.sha256(a+b).hexdigest()[:8],16)
    (out/'codes.mem').write_bytes(a)
    (out/'dict.mem').write_bytes(b)
    vals=dict(SLOTS=len(codes)+2,WORDS=len(rom),CYCLES=total,TAG="32'h%08x"%tag,CASES=ordinal,ID="32'h%08x"%BITS[mode])
    (out/'sizes.vh').write_text(''.join(chr(96)+'define %s %s\n'%(k,v) for k,v in vals.items()))
    print(out,vals,flush=True)
    return tag,total
def build(mode,sim=False):
    out=HERE/('sim' if sim else 'build')/mode/datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    out.mkdir(exist_ok=False,parents=True)
    src=sources(mode)
    tag,total=pack(mode,out)
    if sim:
        os.environ['PATH']=r'C:\modeltech64_10.5\win64;'+os.environ['PATH']
        with (out/'console.txt').open('wb') as f:
            for cmd in [['vlib','work'],['vlog','-work','work','+incdir+'+out.as_posix(),
               *(IP/x for x in src if x.endswith('.v')),HERE/'test_rom.sv'],
               ['vsim','-c','work.test_rom','-do','run -all; quit -f']]:
                subprocess.run(cmd,cwd=out,check=True,stdout=f,stderr=subprocess.STDOUT,timeout=180)
        tail=(out/'console.txt').read_text(errors='replace')[-660:]
        print(tail);check('PASS ROM' in tail,'ROM failed');return
    vivado=os.environ.get('VIVADO_BAT',r'C:\Xilinx\Vivado\2022.2\bin\vivado.bat')
    with (out/'console.txt').open('wb') as f:
        subprocess.run([vivado,'-mode','batch','-nojournal','-log','build.log','-notrace','-source',
                  str(HERE/'trace_build.tcl'),'-tclargs',mode],cwd=out,stdout=f,stderr=subprocess.STDOUT,check=True)
    log=(out/'console.txt').read_text(errors='replace')
    timing=re.search(r'EDGE_TIMING (\S+) (\S+)',log)
    check('EDGE_BUILT' in log and timing and min(map(float,timing.groups()))>=0 and sources(mode)==src,'implementation')
    bit=out/'edges.bit'
    rec=dict(tag=tag,cycles=total,wns=float(timing[1]),whs=float(timing[2]),sources=src,bridge='%08x'%BITS[mode],
             bit=bit.relative_to(HERE).as_posix(),bit_sha256=sha(bit))
    for p in (out/'build.json',out.parent/'latest.json'):p.write_text(json.dumps(rec,indent=2))
    print(mode,timing.groups(),bit)
def run(io,mode):
    rec=read(HERE/'build'/mode/'latest.json')
    check(sources(mode)==rec['sources'] and sha(HERE/rec['bit'])==rec['bit_sha256'],'changed inputs')
    rows=plan(mode)
    result=dict(trials=[],rows=[])
    for t,negative in enumerate([True,False,False,False]):
        check(io.r(16)==rec['tag'],'wrong trace')
        io.w(4 if negative else 0,rec['tag'])
        time.sleep(.03+rec['cycles']/50000000.)
        status,cycles,errors,first=[io.r(k) for k in (0,4,8,12)]
        result['trials'].append(dict(trial=t,negative=negative,cycles=cycles,errors=errors,first=first,status=status))
        check(status==(len(rows)<<4|negative<<3|4) and cycles==rec['cycles'],'playback incomplete')
        for i,row in enumerate(rows):
            data=io.r(4096+4*i)
            ok=data>>16==int(row['cycles']) and data&65535==int(negative)
            result['rows'].append(dict(id=row['id'],trial=t,cycles=data>>16,errors=data&65535,match=ok,packet=io.num))
        check(errors==len(rows)*int(negative) and first==10*int(negative) and all(r['match'] for r in result['rows']),
            ('mismatch',mode,t,errors,first,[x for x in result['rows'] if not x['match']][:5]))
        print(mode,result['trials'][-1],flush=True)
    result['pass']=True
    return result
if __name__=='__main__':
    if len(sys.argv)!=3 or sys.argv[1] not in BITS or sys.argv[2] not in ('build','sim'):raise SystemExit('trace.py uart|mix build|sim')
    build(sys.argv[1],sys.argv[2]=='sim')
