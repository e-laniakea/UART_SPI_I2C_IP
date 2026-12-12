"""Build, check, program or replay one local DaVinci Pro A7 35T test image."""
import argparse
import csv
import datetime as dt
import hashlib
import importlib.util
import io
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent / "rev4"
IP = HERE.parents[1]
RUNS = HERE / "runs"
UART = HERE.parent / "uart_v2"
VIVADO = os.environ.get("VIVADO_BAT", r"C:\Xilinx\Vivado\2022.2\bin\vivado.bat")
FIFO_BANKS = ("fx1", "fx2", "fs0", "fs1", "fs2", "fs3", "ft0", "ft1", "ft2", "ft3")
FFT_EXTRA = ("n128_w24_a1", "n128_w15_a1", "edge_w8", "edge_iter8", "edge_tw8", "edge_f0")


def images():
    if (HERE / "trace.py").is_file():
        choices = {k: (HERE / "build" / k / "latest.json", ident)
                   for k, ident in (("uart", 0x55415238), ("mix", 0x49324338))}
        if (UART / "rate_host.py").is_file():
            choices["rate"] = (UART / "build/rate/latest.json", 0x52415435)
    elif (HERE / "fifo_rev4.v").is_file():
        choices = {"fifo": (HERE / "out/manifest.json", 0x46494638)}
        if (HERE / "legacy/host.py").is_file():
            for k in FIFO_BANKS:
                bridge = int.from_bytes(("FD" + k[1:].upper()).encode(), "big")
                choices[k] = (HERE / "legacy/out" / k / "manifest.json", bridge)
    elif (HERE / "fft_probe.v").is_file():
        choices = {k: (HERE / "images" / k / "latest.json", 0x46465438) for k in ("w14", "w24")}
        if (HERE / "extra/host.py").is_file():
            for k in FFT_EXTRA:
                choices[k] = (HERE / "extra/images" / k / "latest.json", 0x46465439)
    else:
        raise RuntimeError("Place this file under demo/rev4 in an IP checkout")
    return choices


def check(ok, message):
    if not ok:
        raise RuntimeError(str(message))


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load(path):
    spec = importlib.util.spec_from_file_location("local_" + path.stem, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def build(key):
    def call(script, *args):
        path = HERE / script
        print("BUILD", path.name, *args, flush=True)
        subprocess.run([sys.executable, "-B", "-u", "-X", "utf8", path, *args],
                       cwd=path.parent, check=True)

    if key in ("uart", "mix"):
        call(IP / "scripts/run_serial_traces.py", key)
        call("trace.py", key, "sim")
        call("trace.py", key, "build")
    elif key == "rate":
        call(IP / "scripts/run_bus_matrix.py")
        call(UART / "compile.py", key)
    elif key == "fifo":
        call(IP / "scripts/rev4_uvm.py")
        call("check.py")
        call("build.py")
    elif key in FIFO_BANKS:
        call("legacy/check.py")
        call("legacy/build.py", "--jobs", "1", key)
    else:
        # Recreate the entire shared reference set so other profiles stay usable.
        call("regress.py", "--tag", "revised")
        call("regress.py", "--tag", "strict_edges", "--strict-edges")
        call("verify.py", "--revised-only")
        if key in FFT_EXTRA:
            call("extra/prepare.py")
            call("extra/probe_sim.py")
            call("extra/build.py", key)
        else:
            call("probe_sim.py")
            call("build.py", key[1:])


def verify(key):
    manifest, expected_id = images()[key]
    check(manifest.is_file(), f"Missing {manifest}. Run {key} --build first.")
    meta = read(manifest)
    base = UART if key == "rate" else HERE
    bit = (base / meta["bit"]).resolve()
    check(bit.is_relative_to(base.resolve()) and bit.suffix == ".bit", "Unexpected bitstream path")
    check(sha(bit) == meta["bit_sha256"] and int(meta["bridge"], 16) == expected_id,
          "Bitstream or image ID mismatch")
    slacks = (float(meta["wns"]), float(meta["whs"]))
    check(all(math.isfinite(s) and s >= 0 for s in slacks), "Setup/hold timing failure")
    log = (bit.parent / "console.txt").read_text(encoding="utf8", errors="replace")
    check("Vivado v2022.2" in log and "xc7a35tfgg484-2" in log and
          "write_bitstream completed successfully" in log, "Wrong part, build or Vivado version")
    for filename, digest in meta.get("reports", {}).items():
        check(sha(bit.parent / filename) == digest, "Changed report " + filename)

    if key in ("uart", "mix"):
        current = load(HERE / "trace.py").sources(key)
    elif key == "rate":
        current = load(UART / "compile.py").sources(key)
        folder = IP / "results/bus_matrix"
        with (folder / "sources.csv").open(encoding="utf-8-sig") as src:
            sources = list(csv.DictReader(src))
        check(sources and all(sha(IP / r["path"]) == r["sha256"] for r in sources),
              "Stale rate simulation")
        cases = [(group, r["id"]) for group, r, *_ in load(UART / "rate_host.py").cases(folder)]
        check(len(cases) == len(set(cases)) == 2186, "Incomplete rate matrix")
    elif key == "fifo":
        current = load(HERE / "build.py").sources()
        host = load(HERE / "host.py")
        check(host.verify() == meta and len(host.plan()) == 8, "Incomplete FIFO comparison")
    elif key in FIFO_BANKS:
        current = load(HERE / "legacy/build.py").sources(key)
        check(load(HERE / "legacy/host.py").verified(key)[1] == sha(bit), "FIFO bank mismatch")
    else:
        extra = key in FFT_EXTRA
        current = load(HERE / ("extra/build.py" if extra else "build.py")).sources()
        name = key if extra else f"n128_{key}_a2"
        folder = HERE / "evidence/revised"
        sim = read(folder / "summary.json")
        case = sim["cases"][name]
        check(sim["complete"] and case["accepted"] and case["uvm_clean"] and
              case["strict"] != name.startswith("edge_"), "FFT reference failed")
        check(meta["width"] == case["config"]["W_IN"], "FFT width mismatch")
        if extra:
            variant = read(HERE / "extra/variants.json")[name]
            check(meta["profile"] == name and meta["index"] == variant["index"] and
                  case["config"] == variant["config"], "FFT profile mismatch")
        if name.startswith("edge_"):
            gate = read(HERE / "evidence/strict_edges/summary.json")
            ref = gate["cases"][name]
            check(gate["complete"] and ref["accepted"] and not ref["strict"] and
                  ref["output_sha256"] == case["output_sha256"], "Missing strict FFT control")
        files = [*(IP / "rtl").glob("*.v"), *(IP / "rtl/include").glob("*.vh"),
                 *(IP / "tb/uvm").glob("*.sv")]
        check(sim["sources"] == {p.name: sha(p) for p in files}, "Stale FFT simulation")
        check(sha(folder / (name + ".in")) == case["input_sha256"] and
              sha(folder / (name + ".out")) == case["output_sha256"], "Changed FFT vectors")
    check(current == meta["sources"], "Inputs changed. Rebuild before programming.")
    return bit, meta


def crc(data):
    value = 0
    for byte in data:
        value ^= byte
        for _ in range(8):
            value = ((value << 1) ^ (7 if value & 128 else 0)) & 255
    return value


class Link:
    def __init__(self, port, log):
        self.port = port
        self.log = log
        self.num = 0

    def transfer(self, write, addr, value, invalid=False):
        data = struct.pack("<BBHI", 0xa5, 87 if write else 82, addr, value)
        tx = data + bytes([crc(data) ^ int(invalid)])
        check(self.port.write(tx) == 9, "Short UART write")
        rx = self.port.read(7)
        self.num += 1
        self.log.write(f"{self.num},{time.time_ns()},{tx.hex()},{rx.hex()}\n")
        check(len(rx) == 7 and rx[0] == 90 and rx[1] == int(invalid) and rx[-1] == crc(rx[:-1]),
              f"Invalid response to packet {self.num}")
        return int.from_bytes(rx[2:6], "little")

    def w(self, addr, value):
        self.transfer(True, addr, value)

    def r(self, addr):
        return self.transfer(False, addr, 0)

    def check(self, ident):
        check(self.r(0xff00) == ident, "Unexpected bridge")
        self.w(0xff04, 0xa55a0099)
        self.transfer(True, 0xff04, 0x1234, invalid=True)
        check(self.r(0xff04) == 0xa55a0099, "Corrupt CRC was accepted")


def exchange(key, port, log):
    link = Link(port, log)
    ident = images()[key][1]
    link.check(ident)
    if key in ("uart", "mix"):
        data = load(HERE / "trace.py").run(link, key)
    elif key == "rate":
        rows = []

        def emit(group, case, match, observed, diff):
            rows.append(dict(group=group, id=case, match=bool(match), observed=observed,
                             diff=diff, packet=link.num))

        load(UART / "rate_host.py").run(link, IP / "results/bus_matrix", emit)
        check(len(rows) == len({(r["group"], r["id"]) for r in rows}) == 2186, "Rate count")
        data = {"pass": all(r["match"] for r in rows), "rows": rows}
    elif key in FIFO_BANKS:
        data = load(HERE / "legacy/host.py").run(link, key)
    elif key in FFT_EXTRA:
        data = load(HERE / "extra/host.py").run(link, key)
    else:
        data = load(HERE / "host.py").run(link)
        if key.startswith("w"):
            check(data["width"] == int(key[1:]), "Wrong FFT width on device")
    link.check(ident)
    return data, link.num


class Playback:
    def __init__(self, path):
        with path.open(encoding="utf8") as f:
            self.rows = list(csv.DictReader(f))
        self.pos = 0

    def write(self, packet):
        row = self.rows[self.pos]
        self.pos += 1
        check(int(row["no"]) == self.pos and packet.hex() == row["request"],
              f"Unexpected request {self.pos}")
        self.reply = bytes.fromhex(row["reply"])
        return len(packet)

    def read(self, length):
        check(len(self.reply) == length, "Incomplete packet")
        return self.reply


def replay(key, path=None):
    _, meta = verify(key)
    if path is None:
        path = max(RUNS.glob("*_" + key), default=None)
    check(path, "No local run for " + key)
    saved = read(path / "summary.json")
    check(saved["complete"] and saved["key"] == key and meta == saved["build"], "Stale run")
    port = Playback(path / "packets.csv")
    data, count = exchange(key, port, io.StringIO())
    check(port.pos == len(port.rows) == count == saved["packets"] and
          data == saved["data"] and data["pass"], "Readback replay mismatch")
    print("REPLAY_OK", key, count, "packets")
    if key.startswith("edge_"):
        print("Characterization only. This profile fails the 4 LSB / 95 dB numerical limits.")


def run(key, port_name):
    import serial
    from serial.tools import list_ports
    bit, meta = verify(key)
    devices = [d for d in list_ports.comports() if d.device.casefold() == port_name.casefold()
               and (d.vid, d.pid) == (0x1a86, 0x7523)]
    check(len(devices) == 1, "Specify the board CH340 serial port")
    out = RUNS / dt.datetime.now().strftime("%Y%m%d_%H%M%S_%f_" + key)
    out.mkdir(parents=True)
    record = dict(key=key, complete=False, build=meta, host=sha(Path(__file__)),
                  start=dt.datetime.now().astimezone().isoformat(), port=devices[0].device)
    print("OUTPUT", out, flush=True)
    dev = serial.Serial(baudrate=115200, timeout=0.7, write_timeout=1)
    dev.port, dev.dtr, dev.rts = devices[0].device, False, False
    try:
        dev.open()
        with dev, (out / "jtag.txt").open("wb") as text:
            subprocess.run([VIVADO, "-mode", "batch", "-nojournal", "-log", "jtag.log", "-notrace",
                            "-source", HERE.parent / "program.tcl", "-tclargs", bit],
                           cwd=out, stdout=text, stderr=subprocess.STDOUT, check=True)
            text.flush()
            log = (out / "jtag.txt").read_text(encoding="utf8", errors="replace")
            check("BOARD_PROGRAM_OK " in log and "End of startup status: HIGH" in log and
                  "BOARD_PROBE_OK xc7a35t" in log, "Vivado startup check failed")
            time.sleep(0.4)
            dev.reset_input_buffer()
            with (out / "packets.csv").open("w", encoding="ascii") as packets:
                packets.write("no,time_ns,request,reply\n")
                data, count = exchange(key, dev, packets)
        record.update(data=data, packets=count)
        check(data["pass"] and verify(key)[1] == meta, "Board comparison failed")
        record["complete"] = True
    finally:
        record["finish"] = dt.datetime.now().astimezone().isoformat()
        (out / "summary.json").write_text(json.dumps(record, indent=2), encoding="utf8")
    replay(key, out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("key", choices=images())
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--build", action="store_true", help="simulate, implement and verify locally")
    mode.add_argument("--check", action="store_true", help="verify a local build without hardware")
    mode.add_argument("--replay", action="store_true", help="recheck the latest local packet log offline")
    mode.add_argument("--run", action="store_true", help="program SRAM over JTAG and compare via CH340")
    parser.add_argument("--port", help="board CH340 device, required only for --run")
    args = parser.parse_args()
    if args.run != bool(args.port):
        parser.error("Use --port only with --run, and supply both arguments together")
    if args.run:
        run(args.key, args.port)
    elif args.replay:
        replay(args.key)
    else:
        if args.build:
            build(args.key)
        bit, meta = verify(args.key)
        print("VERIFIED", bit, "WNS", meta["wns"], "WHS", meta["whs"])


if __name__ == "__main__":
    main()
