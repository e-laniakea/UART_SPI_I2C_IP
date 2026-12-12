"""Prove sampled behavior of the production common blocks with Yosys SAT.

Run with Python 3 and yosys or yowasp-yosys on PATH. The Python package
yowasp-yosys also works directly (python -m pip install yowasp-yosys).
"""
from pathlib import Path
import importlib.util
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
TB = ROOT / "tb" / "formal"
RTL = ROOT / "rtl" / "common"
FRONT = "reset, input sync and filter (2/3 stages)"
SMALL = "FIFO W8 D4 AF3 AE1"
DEFAULT = "FIFO W8 D16 AF14 AE2"
JOBS = (FRONT, SMALL, DEFAULT)


def yosys(*args, cwd=None):
    exe = shutil.which("yosys") or shutil.which("yowasp-yosys")
    if exe:
        cmd = [exe]
    elif importlib.util.find_spec("yowasp_yosys"):
        cmd = [sys.executable, "-c",
               "from yowasp_yosys import run_yosys; import sys; sys.exit(run_yosys(sys.argv[1:]))"]
    else:
        raise SystemExit("Install Yosys or run python -m pip install yowasp-yosys")
    run = subprocess.run(cmd + list(args), cwd=cwd, timeout=180, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, errors="replace")
    if run.returncode:
        raise SystemExit(run.stdout[-4000:])
    return run.stdout


def check(job, mutation=None):
    """Run induction on clean RTL or seek a *reachable* failure in a mutant."""
    options = ""
    if job == FRONT:
        top = "serial_frontends"
        files = [RTL / f"do254_{name}.v" for name in ("rst_sync", "sync_ff", "glitch_filter")]
        files.append(TB / "serial_frontends.sv")
        properties = 8
    else:
        top = "do254_sync_fifo"
        files = [RTL / "do254_sync_fifo.v"]
        properties = 12
        if job == SMALL:
            options = ("chparam -set DEPTH 4 -set ALMOST_FULL_THRESH 3 "
                       "-set ALMOST_EMPTY_THRESH 1 do254_sync_fifo\n")

    with tempfile.TemporaryDirectory(prefix="serial_sat_") as tmp:
        work = Path(tmp)
        for path in files:
            source = path.read_text(encoding="utf-8")
            if mutation and path.name == mutation[0]:
                _, old, new = mutation
                if source.count(old) != 1 or old == new:
                    raise SystemExit(f"Ambiguous mutation in {path.name}: {old}")
                source = source.replace(old, new)
            if path.name == "do254_sync_fifo.v":
                if source.count("endmodule") != 1:
                    raise SystemExit("Cannot insert FIFO assertions")
                checks = (TB / "fifo_checks.svh").read_text(encoding="utf-8")
                source = source.replace("endmodule", checks + "\nendmodule")
            (work / path.name).write_text(source, encoding="utf-8")

        if mutation:
            mode = "-seq 10 -falsify -dump_json witness.json"
        else:
            mode = "-tempinduct -maxsteps 10 -verify"
        script = ("read_verilog -formal -sv " + " ".join(p.name for p in files) + "\n"
                  + options + f"prep -top {top} -flatten\n"
                  "async2sync\nmemory_map\nopt\nchformal -lower\n"
                  f"select -assert-count {properties} t:$assert\n"
                  "select -assert-count 1 t:$assume\n"
                  f"sat -set-assumes -prove-asserts {mode}\n")
        (work / "run.ys").write_text(script, encoding="utf-8")
        log = yosys("-Q", "-T", "-s", "run.ys", cwd=work)
        if mutation:
            if "SAT proof finished - model found: FAIL!" not in log or not (work / "witness.json").is_file():
                raise SystemExit(log[-4000:])
            return
        lengths = re.findall(r"Base case for induction length (\d+) proven", log)
        if not lengths or "Induction step proven: SUCCESS!" not in log:
            raise SystemExit(log[-4000:])
        return f"PASS  {job}  assertions={properties}  induction k={lengths[-1]}"


def report(name, lines):
    summary = "\n".join(lines) + "\n"
    print(summary, end="")
    (ROOT / "results" / f"{name}_summary.txt").write_text(summary, encoding="utf-8")


if __name__ == "__main__":
    results = [yosys("-V").strip().splitlines()[-1],
               "SAT temporal induction, reset asserted at first sample only as a constraint.",
               "All subsequent resets, inputs and simultaneous operations are unconstrained.",
               "Single-clock digital model (async2sync). No physical CDC or timing claim."]
    results.extend(check(job) for job in JOBS)
    report("formal", results)
