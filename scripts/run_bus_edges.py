"""Run UVM corner cases, an independent per-case audit and legacy fault controls."""
from pathlib import Path
import csv, datetime, hashlib, json, os, re, shutil, subprocess, tempfile
ROOT=Path(__file__).resolve().parents[1]
TB=ROOT/'tb/uvm_edges'
RTL=sorted((ROOT/'rtl').rglob('*.v'))
FILES=[*RTL,*sorted(TB.glob('*.sv*')),TB/'bus_devices.v',Path(__file__)]
def check(ok,why):
    if not ok:raise ValueError(why)
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def hashes():
    return {p.relative_to(ROOT).as_posix():sha(p) for p in FILES}
def run():
    before=hashes()
    os.environ['PATH']=r'C:\modeltech64_10.5\win64;C:\Qt\Tools\mingw730_64\bin;'+os.environ['PATH']
    uvm=Path(shutil.which('vlog')).parents[1]/'verilog_src/uvm-1.2/src'
    base=ROOT/'build/uvm_edges'
    base.mkdir(exist_ok=True,parents=True)
    work=Path(tempfile.mkdtemp(prefix='test_',dir=base))
    print('WORK',work,flush=True)
    def cmd(cwd,*args,log='compile.txt'):
        args=[a.as_posix() if isinstance(a,Path) else str(a) for a in args]
        with (cwd/log).open('ab') as f:
            f.write(('\n$ '+subprocess.list2cmdline(args)+'\n').encode())
            f.flush()
            code=subprocess.call(args,cwd=cwd,stdout=f,stderr=subprocess.STDOUT,timeout=220)
        if code:raise RuntimeError((cwd/log).read_text(errors='replace')[-1800:])
    def test(cwd,negative):
        cwd.mkdir(exist_ok=True)
        files=RTL.copy()
        if negative:
            # Reintroduce only the two original fault conditions in sandbox copies.
            for name,old,mut in [('spi_master_core.v','tx_pending && !bad_cs && (spi_sclk == cpol)','tx_pending && !bad_cs'),
                    ('i2c_master_core.v','(state == ST_TX_BIT || state == ST_RX_ACK) &&','state == ST_TX_BIT &&')]:
                f,=[x for x in RTL if x.name==name]
                s=f.read_text()
                check(s.count(old)==1,name)
                (cwd/name).write_text(s.replace(old,mut))
                files[files.index(f)]=cwd/name
        cmd(cwd,'vlib','work')
        cmd(cwd,'vlog','-work','work',*([] if negative else ['+cover=sbcf']),*files,TB/'bus_devices.v')
        cmd(cwd,'vlog','-sv','-work','work','+define+UVM_NO_DPI','+incdir+'+uvm.as_posix(),
            '+incdir+'+TB.as_posix(),uvm/'uvm_pkg.sv',TB/'bus_edges.sv')
        cmd(cwd,'vsim','-c',*([] if negative else ['-coverage']),'work.bus_edges_tb',
            *(['+NEGATIVE'] if negative else []),'-l','simulation.log','-do',
            ('' if negative else 'coverage save -onexit cases.ucdb; ')+'run -all; quit -f',log='console.txt')
        log=(cwd/'simulation.log').read_text(encoding='utf8',errors='replace')
        check(not re.search(r'\*\* (?:Fatal|Error)',log) and 'Errors: 0,' in log,log[-1200:])
        cases={}
        for n,fields in re.findall(r'^# EDGE_CASE (\d+) (.*)$',log,re.M):
            n=int(n)
            check(n not in cases,n)
            label='SPI' if n<280 else 'I2C'
            cases[n]=dict(id=label+'-%03d'%(n if n<280 else n-280),ordinal=n,**dict(x.split('=') for x in fields.split()))
        plan=({*range(8,16),286,287,288} if negative else set(range(328)))
        check(set(cases)==plan,('cases',len(cases),log[-1200:]))
        failed={k for k,v in cases.items() if int(v['errors'])}
        check(failed==(plan if negative else set()),('mismatches',sorted(failed)[:12]))
        check('EDGE_COMPLETE rows=%d failed=%d'%(len(plan),len(failed)) in log,log[-900:])
        for level,num in [('ERROR',len(failed)),('FATAL',0)]:
            check(re.findall(r'UVM_'+level+r'\s*:\s*(\d+)',log)==[str(num)],level)
        if negative:return cases
        for n,row in cases.items():
            def expect(**pairs):
                for key,v in pairs.items():check(row[key].lower()==str(v),(n,key,v,row[key]))
            if n<280:
                # The measured level is sampled before the two RX reads.
                expect(same_edge=0,edges=32,samples=16,level=2,status='00000294')
                check(int(row['stable_clocks'])>=1,row)
                if n<24: expect(kind=n>>3,old_pol=(n>>2)&1,pha=(n>>1)&1,next_cs=n&1,rx0='00',rx1='00')
                else:
                    j=n-24
                    expect(kind=3,old_pol=j>>7,pha=j>>6&1,new_pol=j>>5&1,new_pha=j>>4&1,
                        hold=j>>3&1,next_cs=j>>2&1,div=5 if j&2 else 0,lsb=j&1,rx0='9d',rx1='46')
            else:
                k,r=divmod(n-280,3)
                expect(kind=k,div=(124,30,12)[r],first='a5',release_bad=0,slave_err='00',stops=1+int(k>=4))
                if k==2:expect(a_arb=1,a_drives19=0,second='ff',b_count=2,b_err='00',a_err='02')
                if k>=4:
                    expect(second='ff',w1c=1,path=(k-4)//4,lose=(k//2)%2,second_ack=k%2,
                           a_arb=1-(k//2)%2,b_arb=(k//2)%2)
        cmd(cwd,'vcover','report','-cvg','-details','cases.ucdb',log='bins.txt')
        bins=(cwd/'bins.txt').read_text(errors='replace')
        check(re.search(r'covered/total bins:\s+328\s+328\b',bins),'edge bins')
        return cases
    good=test(work,False)
    neg=test(work/'negative',True)
    check(before==hashes(),'source changes during regression')
    dest=ROOT/'results/bus_edges'
    dest.mkdir(exist_ok=True,parents=True)
    for name in ['events.txt','simulation.log','compile.txt','bins.txt']:
        shutil.copyfile(work/name,dest/name)
    shutil.copyfile(work/'negative/simulation.log',dest/'negative.log')
    for proto in ('SPI','I2C'):
        rows=[v for v in good.values() if v['id'].startswith(proto)]
        with (dest/(proto+'.csv')).open('w',encoding='utf-8-sig',newline='') as f:
            w=csv.DictWriter(f,fieldnames=rows[0].keys());w.writeheader();w.writerows(rows)
    info=dict(complete=True,time=datetime.datetime.now().astimezone().isoformat(),sources=before,
              negative_cases=list(neg.values()),cycles=sum(int(r['cycles']) for r in good.values()),
              sim={n:sha(dest/n) for n in ['events.txt','simulation.log','bins.txt','SPI.csv','I2C.csv','negative.log']})
    (dest/'summary.json').write_text(json.dumps(info,indent=2))
    print('UVM EDGE PASS',len(good),'cases',info['cycles'],'clocks, negative checks',len(neg),flush=True)
if __name__=='__main__':run()
