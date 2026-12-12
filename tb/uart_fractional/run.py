"""Run two independent UART regressions. Requires Icarus Verilog and Python 3."""
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[1] / 'rtl'
LOCAL = Path('C:/iverilog/bin')


def tool(name):
    exe = LOCAL / (name + '.exe')
    if exe.is_file():
        return str(exe)
    return shutil.which(name) or name


def main():
    sources = [str(p) for folder in ('common', 'uart') for p in sorted((RTL / folder).glob('*.v'))]
    sources.append(str(HERE / 'tb_uart_fractional.sv'))
    output = []
    with TemporaryDirectory(dir=HERE) as temporary:
        for top in ('tb_uart_fractional', 'tb_baud_max'):
            obj = Path(temporary) / (top + '.vvp')
            subprocess.run([tool('iverilog'), '-g2012', '-Wall', '-s', top, '-o', obj, *sources],
                           cwd=temporary, check=True)
            run = subprocess.run([tool('vvp'), obj], cwd=temporary, text=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            print(run.stdout, end='', flush=True)
            run.check_returncode()
            lines = run.stdout.splitlines()
            if 'PASS ' + top not in lines or any('ERROR' in x or 'FATAL' in x for x in lines):
                raise RuntimeError('Incomplete run for ' + top)
            output.extend(x for x in lines if x.startswith('PASS '))
    (HERE / 'results.txt').write_text('\n'.join(output) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
