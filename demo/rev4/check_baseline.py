"""Reproduce the two archived negative controls, with no edits to the live RTL."""
import hashlib,json,shutil,sys,tempfile,subprocess
from pathlib import Path
HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
for mode in ('uart','mix'):
    name=mode+'_old'
    ref=IP/'results/rev4'/name
    meta=json.loads((ref/'summary.json').read_text())
    with tempfile.TemporaryDirectory() as td:
        work=Path(td)
        for rel,digest in meta['sources'].items():
            old=HERE/'baseline'/(Path(rel).name+'.orig')
            src=old if old.is_file() else IP/rel
            if sha(src)!=digest:raise RuntimeError('Baseline input changed '+rel)
            dest=work/rel
            dest.parent.mkdir(parents=True,exist_ok=True)
            shutil.copyfile(src,dest)
        subprocess.run([sys.executable,'-B','-X','utf8',work/'scripts/run_serial_traces.py',mode,'--legacy'],check=True)
        generated=work/'results/rev4'/name
        if (sha(generated/'cases.csv')!=meta['files']['cases.csv'] or
            sha(ref/'cases.csv')!=meta['files']['cases.csv']):raise RuntimeError(mode+' outcomes changed')
        print('REPRODUCED EXPECTED FAILURES',mode,meta['errors'],flush=True)
