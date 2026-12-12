"""Run baseline, protocol UVM, UART characterization and fault controls.

Only writes to build/uvm_matrix/<unique> and results/uvm_fractional. The original
simulation library, reports, and all DUT sources are left untouched.
"""
import argparse
import csv
import datetime as dt
import hashlib
import itertools
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TB = ROOT / 'tb/uvm_matrix'
BASE = dict(tb_uart='TB_UART PASSED', tb_spi='TB_SPI PASSED', tb_i2c='TB_I2C PASSED',
            tb_i2c_recovery='TB_I2C_RECOVERY PASSED', tb_uart_spi_limits='TB_UART_SPI_LIMITS PASSED',
            tb_bus_timing='PASS bus timing checks', tb_serial_edges='PASS serial edge checks',
            serial_uvm_tb='serial_subsys_test PASSED')
TOPS = dict(UART='uart_matrix_tb', SPI='spi_matrix_tb', I2C='i2c_matrix_tb')
RATES = (9600,19200,38400,57600,115200,230400,460800,781250,1562500,3125000)
PROBE = sorted((*RATES,1200,2400,4800,14400,28800,76800,921600,1000000,1500000,2000000,3000000))
FORMATS = [f'{d}{p}{s}' for d,p,s in itertools.product(range(5,9),'NEO',(1,2))]
FAULTS = dict(NACK=1,STRETCH=0,ARB=2,CLEAR=4,GAP=4)
TIMING = {100:(124,250,250),400:(30,65,60),1000:(12,25,25)}
MUTATE = {
    'UART': ('uart_tx.v', 'cfg_stop2  <= stop_bits;', "cfg_stop2  <= 1'b0;", 'UART_MATRIX'),
    'SPI': ('spi_master_core.v', 'cfg_lsb    <= lsb_first;', "cfg_lsb    <= 1'b0;", 'SPI_DATA'),
    'I2C': ('i2c_master_core.v', 'assign hold_low = q;', "assign hold_low = q + 2;", 'TIMING')
}

def require(ok, why):
    if not ok:
        raise ValueError(why)

def div(b):
    # Choose the smaller absolute baud error, comparing BOTH integer neighbors.
    n=max(1,3125000//b)
    return min((n,n+1),key=lambda v:abs(3125000/v-b))-1

def expected():
    """Independent enumeration. An extra ID cannot stand in for a missing one."""
    product = itertools.product
    uart={}
    for b,d,p,s in product(RATES,range(5,9),'NEO',(1,2)):
        cpb=16*(div(b)+1)
        skew=b==115200 or b>=781250
        uart[f'UART_D{d}_{p}_S{s}_B{b}']=dict(
            clk_hz=50000000,target_baud=b,div=div(b),bit_cycles=cpb,bits=d,parity=p,stops=s,
            tx_frames=2,tx_frame_cycles=cpb*(1+d+(p!='N')+s),tx_stop_cycles=cpb*s,
            tx_baud=int(50000000/cpb+.5),rx_frames=3,rx_baud=b,
            parity_faults=int(p!='N'),frame_faults=1,skew_frames=4*skew,skew_ppm=20000*skew)
    spi={}
    for role,divs,css in (('M',(0,1,2,3,5,11),range(8)), ('S',(3,5,11),(0,))):
        for w,m,l,v,c,h in product((8,16,32),range(4),range(2),divs,css,range(2)):
            half=max(2,v)+1
            spi[f'{role}-W{w}-M{m}-L{l}-D{v}-C{c}-H{h}']=dict(
                role=role,width=w,mode=m,cpol=m//2,cpha=m%2,lsb=l,div=v,cs=c,hold=h,
                half=half,edges=w*4,samples=w*2,frames=2-h,words=2)
    i2c={}
    for k,(v,lo,hi) in TIMING.items():
        base=dict(khz=k,div=v,low=lo,high=hi,period=lo+hi)
        for a,n,op in product((8,58,119),(1,2,8,16),('WR','RD','RS')):
            i2c[f'K{k}-A{a:02X}-L{n}-{op}']=dict(
                **base,addr=a,len=n,op=op,tx={'WR':n,'RD':0,'RS':2}[op],rx=0 if op=='WR' else n,
                starts=1+(op=='RS'),stops=1,ack=n+{'WR':1,'RD':0,'RS':3}[op],
                nack=int(op!='WR'),err=0,recovery=0,clear_pulses=0)
        for op,err in FAULTS.items():
            i2c[f'K{k}-A52-L1-{op}']=dict(**base,addr=82,len=1,op=op,err=err,recovery=1,
                                          clear_pulses=9 if op=='CLEAR' else 0)
    def fields(b,fmt,p,profile):
        q=(800000000+b//2)//b if profile=='RATE' else {781250:1046,1562500:523}[b]
        peer=b if profile!='WIRE' else {781250:750000,1562500:1500000}[b]
        return dict(target=b,format=fmt,phase=p,div=q//256-1,frac=q%256,peer=peer,
                    bit_ns=20*((17*q)//256-q//256),sent=8)
    rate={f'B{b}-{fmt}-P{p}':fields(b,fmt,p,'RATE')
          for b in PROBE for fmt in FORMATS for p in range(4 if b>=9600 else 1)}
    profiles={k:{f'B{b}-{fmt}-P{p}':fields(b,fmt,p,k)
                 for b in (781250,1562500) for fmt in FORMATS for p in range(4)} for k in ('PAIR','WIRE')}
    return dict(UART=uart,SPI=spi,I2C=i2c,RATE=rate,**profiles)

def parse(text,key,wanted):
    prefix=key+'_CASE ' if key in ('RATE','PAIR','WIRE') else f'MATRIX_CASE {key} '
    rows={}
    for line in text.splitlines():
        line=line.removeprefix('# ').strip()
        if not line.startswith(prefix):
            continue
        label,*tokens=line[len(prefix):].split()
        require(label not in rows and label in wanted,f'{key} duplicate or unexpected {label}')
        row=dict(id=label)
        for token in tokens:
            k,v=token.split('=')
            require(k not in row and v,f'{label} duplicate or empty {k}')
            row[k]=v
        for k,v in wanted[label].items():
            require(row.get(k)==str(v),f'{label} {k}={row.get(k)}, expected {v}')
        if key=='UART':
            ppm=(50000000/int(row['bit_cycles'])/int(row['target_baud'])-1)*1e6
            require(abs(int(row['err_ppm'])-ppm)<=0.501,f'{label} ppm mismatch')
        if key=='SPI':
            for field in ('tx0','tx1','rx0','rx1'):
                require(int(row[field],16)<2**int(row['width']),f'{label} width mismatch')
        if key=='I2C' and row['op']=='STRETCH':
            require(int(row['stretch'])>=int(row['period'])+13,f'{label} missing stretch')
        rows[label]=row
    require(rows.keys()==wanted.keys(),f'{key} missing {sorted(wanted.keys()-rows.keys())[:6]}')
    if key in TOPS:
        require(re.findall(r'MATRIX_PASS (\w+) (\d+)',text)==[(key,str(len(wanted)))],key+' missing pass')
    return list(rows.values())

def summarize_rate(rows):
    results=[]
    grouped={(b,f):[] for b,f in itertools.product(PROBE,FORMATS)}
    for r in rows:
        grouped[int(r['target']),r['format']].append(r)
    for (b,fmt),group in grouped.items():
        totals={k:sum(int(r[k]) for r in group) for k in
                ('sent','rx_count','rx_misaligned','frame_err','parity_err','tx_bad_data','tx_bad_framing','tx_bad_parity')}
        good=sum(r['rx_count']==r['sent'] and all(int(r[k])==0 for k in
                 ('rx_misaligned','frame_err','parity_err','tx_bad_data','tx_bad_framing','tx_bad_parity')) for r in group)
        d=int(group[0]['div'])
        frac=int(group[0]['frac'])
        actual=800000000/(256*(1+d)+frac)
        results.append(dict(target=b,format=fmt,div=d,frac=frac,actual=round(actual,3),
                            error_pct=round(100*(actual/b-1),4),phases=len(group),clean=good,
                            **totals,result='MATCH' if good==len(group) else 'MISMATCH'))
    return results

def write_rows(path,rows):
    with path.open('w',encoding='utf-8-sig',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def stamp():
    return dt.datetime.now().astimezone().isoformat(timespec='seconds')

def run(ip,build,report):
    src=ip/'tb'
    rtl=sorted((ip/'rtl').rglob('*.v'))
    benches=[src/'common/apb_bfm.sv',*(src/'unit'/f'{name}.sv' for name in list(BASE)[:-1]),
             src/'uvm/subsys_uvm_if.sv',src/'uvm/serial_uvm_pkg.sv',src/'uvm/serial_uvm_tb.sv',
             *(TB/f'{name}.sv' for name in ('uart_matrix','spi_matrix','i2c_matrix','uart_rate_probe'))]
    files=rtl+benches+list(TB.glob('*.svh'))+[Path(__file__).resolve(),ROOT/'scripts/serial_matrix_view.py']
    before={f:digest(f) for f in files}
    for directory in ('C:/modeltech64_10.5/win64','C:/Qt/Tools/mingw730_64/bin'):
        if Path(directory).is_dir() and ('mingw' in directory or not shutil.which('vlog')):
            os.environ['PATH']=str(Path(directory))+os.pathsep+os.environ['PATH']
    require(shutil.which('vlog'),'ModelSim vlog not found in PATH')
    uvm=Path(shutil.which('vlog')).parents[1]/'verilog_src/uvm-1.2/src'
    require((uvm/'uvm_pkg.sv').is_file(),f'Need UVM 1.2 at {uvm}')
    meta=dict(started=stamp(),clock_hz=50000000,simulator=str(shutil.which('vsim')),
              uvm_pkg_sha256=digest(uvm/'uvm_pkg.sv'),tests={},controls={})
    def cmd(*args,log='build.txt',cwd=build):
        args=[a.as_posix() if isinstance(a,Path) else a for a in args]
        with (report/log).open('ab') as f:
            f.write(('\n$ '+subprocess.list2cmdline(args)+'\n').encode())
            f.flush()
            subprocess.run(args,cwd=cwd,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=600)
    def compile_lib(cwd,sources,tbs,coverage):
        cmd('vlib','work',cwd=cwd)
        cmd('vlog','-work','work','-lint',*(['+cover=sbcf'] if coverage else []),*sources,cwd=cwd)
        cmd('vlog','-sv','-work','work','+define+UVM_NO_DPI',f'+incdir+{uvm.as_posix()}',
            f'+incdir+{TB.as_posix()}',uvm/'uvm_pkg.sv',*tbs,cwd=cwd)
    def sim(top,negative=None):
        cwd=build if not negative else build/negative
        name=top if not negative else 'negative_'+negative
        print('Running',name,flush=True)
        do='run -all; quit -f'
        if not negative:
            do=f'coverage save -onexit {top}.ucdb; '+do
        cmd('vsim','-c',*(['-coverage'] if not negative else []),f'work.{top}',
            '-l','sim.txt','-do',do,cwd=cwd,log='console.txt')
        f=report/f'{name}.txt'
        shutil.copyfile(cwd/'sim.txt',f)
        s=f.read_text(encoding='utf-8',errors='replace')
        require('Errors: 0,' in s and not re.search(r'\*\* (?:Fatal|Error)|APB_ASSERT|\bERROR\b',s),
                f'{name} simulator error')
        if negative:
            return s
        require((cwd/f'{top}.ucdb').stat().st_size>0,top+' UCDB missing')
        if top in TOPS.values() or top=='serial_uvm_tb':
            for severity in ('ERROR','FATAL'):
                require(re.findall(rf'UVM_{severity}\s*:\s*(\d+)',s)==['0'],top+' '+severity)
        if top in BASE:
            require(BASE[top] in s,top+' PASS missing')
        meta['tests'][top]=dict(transcript=f.name,status='complete' if top=='uart_rate_probe_tb' else 'pass',
                                warnings=int(re.findall(r'Errors: 0, Warnings: (\d+)',s)[-1]))
        return s

    compile_lib(build,rtl,benches,True)
    plan=expected()
    data={}
    for top in BASE:
        sim(top)
    for key,top in TOPS.items():
        data[key]=parse(sim(top),key,plan[key])
        write_rows(report/f'{key.lower()}.csv',data[key])
        meta['tests'][top]['unique_rows']=len(data[key])
        cmd('vcover','report','-cvg','-details',f'{top}.ucdb',log=key.lower()+'_bins.txt')
        bins=(report/(key.lower()+'_bins.txt')).read_text(encoding='utf-8',errors='replace')
        crosses={'UART':{'formats::all_formats':240},
                 'SPI':{'master_cross::all_master':2304,'slave_cross::all_slave':144},
                 'I2C':{'transfers::matrix':108,'faults::matrix':15}}[key]
        for cross,n in crosses.items():
            require(re.search(rf'Cross\s+{cross}\s+100\.0%\s+100\s+Covered\s+covered/total bins:\s+{n}\s+{n}\b',bins),
                    'Missing or incomplete ModelSim covergroup cross '+cross)
        meta['tests'][top]['verified_cross_bins']=crosses
    s=sim('uart_rate_probe_tb')
    require(s.count('RATE_PROBE_DONE')==1 and 'STOP_PROBE cfg=8N2 peer=8N1 baud=115200 sent=8 received=8 frame_err=0 status=00' in s,
            'Incomplete UART characterization')
    require('STRICT_STOP received=1 frame_err=7 status=02 last=3c' in s,'strict stop failed')
    for profile in ('PAIR','WIRE'):
        pair=parse(s,profile,plan[profile])
        require(all(row['rx_count']=='8' and all(int(row[k])==0 for k in
              ('rx_misaligned','frame_err','parity_err','tx_bad_data','tx_bad_framing','tx_bad_parity')) for row in pair),profile+' errors')
        write_rows(report/('uart_'+profile.lower()+'.csv'),pair)
    phases=parse(s,'RATE',plan['RATE'])
    write_rows(report/'uart_phases.csv',phases)
    data['RATE']=summarize_rate(phases)
    write_rows(report/'uart_rates.csv',data['RATE'])
    meta['rate_mismatches']={b:sum(r['target']==b and r['result']=='MISMATCH' for r in data['RATE'])
                              for b in PROBE}
    meta['stop_probe']=re.search('STOP_PROBE .*',s)[0]
    print('UART nominal-rate mismatches:',meta['rate_mismatches'],flush=True)
    # Keep characterization and injected faults out of normal coverage.
    cmd('vcover','merge','combined.ucdb',*(f'{t}.ucdb' for t in (*BASE,*TOPS.values())))
    cmd('vcover','report','-totals','-code','sbcf','combined.ucdb',log='rtl_coverage.txt')
    cmd('vcover','report','-byfile','-code','sbcf','combined.ucdb',log='rtl_byfile.txt')
    for key,(filename,old,new,tag) in MUTATE.items():
        cwd=build/key
        cwd.mkdir()
        orig,=[p for p in rtl if p.name==filename]
        code=orig.read_text(encoding='utf-8')
        require(code.count(old)==1,'Mutation site changed in '+filename)
        copy=cwd/filename
        copy.write_text(code.replace(old,new),encoding='utf-8')
        compile_lib(cwd,[copy if p==orig else p for p in rtl],[TB/(key.lower()+'_matrix.sv')],False)
        s=sim(TOPS[key],negative=key)
        hits=re.findall(r'^# UVM_(?:ERROR|FATAL) .*\['+tag+r'\].*',s,re.M)
        require(hits and 'MATRIX_PASS ' not in s,key+' mutation not detected at '+tag)
        meta['controls'][key]=dict(file=filename,original=old,mutated=new,tag=tag,
                                  detections=len(hits),first=hits[0],sha256=digest(copy))
    require(all(digest(f)==h for f,h in before.items()),'Sources changed during regression')
    write_rows(report/'sources.csv',[dict(path=(f.relative_to(ROOT) if f.is_relative_to(ROOT)
        else f.relative_to(ip)).as_posix(),sha256=h) for f,h in before.items()])
    meta['finished']=stamp()
    (report/'summary.json').write_text(json.dumps(meta,indent=2),encoding='utf-8')
    from serial_matrix_view import render
    render(report,data,meta)

if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--ip',type=Path,default=ROOT,help='Optional source tree for baseline RTL and tests')
    ap.add_argument('--strict-rates',action='store_true',help='Exit 2 after publication if any nominal rate has a mismatch')
    args=ap.parse_args()
    base=ROOT/'build/uvm_matrix'
    base.mkdir(parents=True,exist_ok=True)
    work=Path(tempfile.mkdtemp(prefix='sim_',dir=base))
    stage=work/'report'
    stage.mkdir()
    print('Fresh simulation directory',work,flush=True)
    run(args.ip.resolve(),work,stage)
    out=ROOT/'results/uvm_fractional'
    out.mkdir(parents=True,exist_ok=True)
    for f in stage.iterdir():
        if f.name!='console.txt':
            shutil.copyfile(f,out/f.name)
    mismatches=json.loads((out/'summary.json').read_text(encoding='utf-8'))['rate_mismatches']
    print('UVM matrices and fault controls verified. Nominal-rate mismatches:',sum(mismatches.values()),'of 504')
    print(out/'index.html')
    if args.strict_rates and any(mismatches.values()):
        raise SystemExit(2)
