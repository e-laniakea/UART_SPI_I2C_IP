"""Read-only RTL simulation. Exit 2 means a captured result violated a check."""
import argparse
import datetime
import hashlib
import itertools
import json
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
TESTS = {"SPI": "tb_spi_cpol", "I2C": "tb_i2c_read_arbitration"}
SOURCES = {
    "SPI": ["common/do254_rst_sync.v", "common/serial_apb_regs.v",
            "spi/spi_master_core.v", "spi/spi_master_apb_top.v"],
    "I2C": ["common/do254_glitch_filter.v", "i2c/i2c_master_core.v", "i2c/i2c_slave_core.v"]
}
COMMON = ["common/do254_sync_ff.v", "common/do254_sync_fifo.v"]


def execute(command, cwd):
    proc = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          timeout=60, encoding="utf-8", errors="replace")
    if proc.returncode:
        raise RuntimeError(proc.stdout)
    return proc.stdout


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def simulate(bus, rtl, tmp, metadata):
    name = TESTS[bus]
    bench = HERE / (name + ".sv")
    sources = [rtl / source for source in COMMON + SOURCES[bus]]
    for source in sources:
        metadata["sha256"][source.relative_to(rtl.parent).as_posix()] = digest(source)
    metadata["sha256"][bench.name] = digest(bench)
    binary = Path(tmp) / (name + ".vvp")
    log = execute(["iverilog", "-g2012", "-Wall", "-s", name, "-o", binary, bench, *sources], tmp)
    log += execute(["vvp", binary], tmp)
    rows = [dict(item.split("=", 1) for item in line.split()[1:])
            for line in log.splitlines() if line.startswith(bus + " ")]
    fields = ("kind", "old_pol", "pha", "next_cs") if bus == "SPI" else ("kind", "div")
    expected = (itertools.product(range(3), range(2), range(2), range(2)) if bus == "SPI"
                else itertools.product(range(4), [124, 30, 12]))
    if ("DONE " + bus not in log.splitlines()
            or sorted(tuple(int(row[k]) for k in fields) for row in rows) != sorted(expected)):
        raise ValueError("Missing or duplicate probes\n" + log)
    return log, rows


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--ip", type=Path, default=HERE.parents[1], help="Directory containing rtl/")
    p.add_argument("--output", type=Path, default=HERE / "results")
    p.add_argument("--strict-spi", action="store_true", help="Also reject zero-clock CPOL lead time")
    args = p.parse_args()
    rtl = args.ip.resolve() / "rtl"
    summary = {"timestamp": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
               "clock_hz": 50000000, "strict_spi": args.strict_spi,
               "sha256": {Path(__file__).name: digest(Path(__file__))}}
    with tempfile.TemporaryDirectory() as tmp:
        summary["iverilog"] = execute(["iverilog", "-V"], tmp).splitlines()[0]
        spi_log, spi = simulate("SPI", rtl, tmp, summary)
        i2c_log, i2c = simulate("I2C", rtl, tmp, summary)
    simultaneous = [r for r in spi if r["kind"] == "1" and r["same_edge"] == "1"]
    ack_conflicts = [r for r in i2c if r["kind"] == "2"]
    failed = [r for r in ack_conflicts if
              (r["a_arb"], r["a_drives19"], r["a_err"], r["b_err"], r["slave_err"],
               r["b_count"], r["first"], r["second"], r["stops"]) !=
              ("1", "0", "02", "00", "00", "2", "a5", "ff", "1")]
    summary["spi"] = {"controls": 16, "in_flight": 8, "simultaneous_edges": len(simultaneous)}
    summary["i2c"] = {"controls": 9, "ack_conflicts": len(ack_conflicts),
                      "failed_divisors": [int(r["div"]) for r in failed]}
    summary["exit_code"] = 2 if failed or (args.strict_spi and simultaneous) else 0
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "spi.txt").write_text(spi_log, encoding="utf-8")
    (args.output / "i2c.txt").write_text(i2c_log, encoding="utf-8")
    (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print("SPI", summary["spi"])
    print("I2C", summary["i2c"])
    return summary["exit_code"]


if __name__ == "__main__":
    raise SystemExit(main())
