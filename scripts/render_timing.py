"""Render standalone SVGs using a local WaveDrom Editor bundle and Chromium."""
from pathlib import Path
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
import xml.etree.ElementTree as ET


def render():
    root = Path(__file__).resolve().parents[1] / 'docs' / 'timing'
    entries = sorted((root / 'src').glob('*.json'))
    if not entries:
        raise SystemExit('No WaveJSON in docs/timing/src')
    editor = Path(sys.argv[1] if len(sys.argv)>1 else os.environ.get('WAVEDROM_EDITOR','wavedrom-editor.exe'))
    browser = os.environ.get('WAVEDROM_BROWSER') or next((str(p) for p in [
        Path(os.environ.get('ProgramFiles',''))/'Google/Chrome/Application/chrome.exe',
        Path(os.environ.get('ProgramFiles(x86)',''))/'Microsoft/Edge/Application/msedge.exe'] if p.is_file()),None) or shutil.which('chromium')
    if not editor.is_file() or not browser:
        raise SystemExit('Set WAVEDROM_EDITOR and WAVEDROM_BROWSER to the editor and Chromium executable paths.')
    waves = [json.loads(p.read_text(encoding='utf-8')) for p in entries]
    with tempfile.TemporaryDirectory(prefix='waves-') as temp:
        d = Path(temp)
        with zipfile.ZipFile(editor) as bundle:
            for name in ['skins/default.js','wavedrom.min.js']:
                (d/Path(name).name).write_bytes(bundle.read(name))
        html = '''<!doctype html><meta charset="utf-8"><script src="default.js"></script>
<script src="wavedrom.min.js"></script><div id="plot0"></div><script>
const waves=DATA;
const output=waves.map(obj=>{
 const plot=document.getElementById('plot0'); plot.replaceChildren();
 WaveDrom.RenderWaveForm(0,obj,'plot');
 const s=plot.querySelector('svg');
 const ns='http://www.w3.org/2000/svg';
 const rect=document.createElementNS(ns,'rect');
 rect.setAttribute('width','100%');rect.setAttribute('height','100%');rect.setAttribute('fill','#fff');
 s.insertBefore(rect,s.firstChild);
 const title=document.createElementNS(ns,'title');title.textContent=obj.head.text;s.prepend(title);
 s.setAttribute('role','img');
 return new XMLSerializer().serializeToString(s);
});
document.body.textContent=btoa(unescape(encodeURIComponent(JSON.stringify(output))));
</script>'''.replace('DATA',json.dumps(waves).replace('<',r'\u003c'))
        page=d/'render.html'
        page.write_text(html,encoding='utf-8')
        result=subprocess.run([browser,'--headless','--disable-gpu','--disable-background-networking','--no-first-run',
            '--user-data-dir='+str(d/'profile'),'--dump-dom',page.as_uri()],capture_output=True,timeout=90,check=True)
        body=result.stdout.split(b'<body>')[-1].split(b'</body>')[0].strip()
        if body.startswith(b'<'):
            raise RuntimeError('WaveDrom rendering failed: '+result.stderr.decode(errors='replace')[-500:])
        diagrams=json.loads(base64.b64decode(body))
    if len(diagrams)!=len(waves):
        raise ValueError('Incomplete render')
    (root/'svg').mkdir(exist_ok=True)
    for p,svg in zip(entries,diagrams):
        tree=ET.fromstring(svg)
        if not tree.tag.endswith('svg') or 'NaN' in svg or '<script' in svg or not tree.findall('.//{*}use'):
            raise ValueError('Invalid SVG: '+p.name)
        (root/'svg'/p.with_suffix('.svg').name).write_bytes((svg+'\n').encode('utf8'))
    print('Rendered',len(diagrams),'diagrams in',root)


if __name__=='__main__':
    render()
