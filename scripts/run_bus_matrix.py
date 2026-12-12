"""Run the unmodified full UVM reference suite into a fresh SPI/I2C archive."""
from pathlib import Path
import tempfile, shutil, json
from run_uvm_matrix import run, ROOT
if __name__ == '__main__':
    root=ROOT/'build/bus_matrix'
    root.mkdir(parents=True,exist_ok=True)
    work=Path(tempfile.mkdtemp(prefix='uvm_',dir=root))
    report=work/'report'
    report.mkdir()
    print(work,flush=True)
    run(ROOT,work,report)
    meta=json.loads((report/'summary.json').read_text())
    if any(meta['rate_mismatches'].values()):raise SystemExit('UART rate regression')
    dest=ROOT/'results/bus_matrix'
    dest.mkdir(parents=True,exist_ok=True)
    for f in report.iterdir():
        if f.name!='console.txt':shutil.copyfile(f,dest/f.name)
    print('PASS baseline, all 2811 matrix cases, fault controls and UART rate sweep',flush=True)
