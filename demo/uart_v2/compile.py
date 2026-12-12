"""Isolated, source-checked Vivado 2022.2 build."""
import datetime as dt
from pathlib import Path
import hashlib,json,os,subprocess,re,sys
HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]
VIVADO=os.getenv('VIVADO_BAT',r'C:\Xilinx\Vivado\2022.2\bin\vivado.bat')
def sha(f):
    return hashlib.sha256(f.read_bytes()).hexdigest()
def sources(key):
    files=sorted((IP/'rtl').rglob('*.v'))+[HERE.parent/'common/board.xdc',HERE.parent/'common/demo_bridge.v',
        HERE/'build.tcl',HERE/'matrix_top.v',HERE/(key+'_engine.v')]
    return {f.relative_to(IP).as_posix():sha(f) for f in files}
def build(key):
    if key not in ('rate','uart','spi','i2c'): raise ValueError(key)
    src=sources(key)
    out=HERE/'build'/key/dt.datetime.now().strftime('%Y%m%d_%H%M%S')
    out.mkdir(parents=True)
    print('BUILD',out,flush=True)
    with (out/'console.txt').open('wb') as f:
        rc=subprocess.call([VIVADO,'-mode','batch','-nojournal','-log','build.log','-notrace','-source',
           str(HERE/'build.tcl'),'-tclargs',key],cwd=out,stdout=f,stderr=subprocess.STDOUT)
    data=(out/'console.txt').read_text(encoding='utf-8',errors='replace')
    print(data[-1250:],flush=True)
    timing=re.search(r'MATRIX_TIMING \w+ WNS=(\S+) WHS=(\S+)',data)
    success=re.search(r'MATRIX_BUILT '+key+' (\w+)',data)
    if rc or not timing or not success or min(map(float,timing.groups()))<0 or src!=sources(key):
        raise RuntimeError('Build failed or source files changed during compilation')
    bit=out/(key+'.bit')
    record=dict(image=key,bridge=success[1],bit=bit.relative_to(HERE).as_posix(),bit_sha256=sha(bit),
                wns=float(timing[1]),whs=float(timing[2]),sources=src)
    for path in (out/'build.json',out.parent/'latest.json'):
        path.write_text(json.dumps(record,indent=2))
if __name__=='__main__': build(sys.argv[1])
