"""Exercise the demo with Icarus wire-level peers. No physical port is opened."""
from pathlib import Path
import argparse
import json
import subprocess
import tempfile
import threading
import zlib

HERE = Path(__file__).resolve().parent
import serial_test


class Sim:
    poll_timeout = 20.0

    def __init__(self, proc):
        self.proc = proc

    def call(self, op, addr=0, value=0):
        print(f"{op} {addr:x} {value:x}", file=self.proc.stdin, flush=True)
        resp = self.proc.stdout.readline().split()
        if len(resp) != 3 or resp[0] != 'R':
            raise RuntimeError(f"vvp stopped: {resp}")
        if resp[1] != '0':
            raise PermissionError(f"backend error at 0x{addr:x}")
        return int(resp[2], 16)

    def read(self, addr):
        return self.call(0, addr)

    def write(self, addr, value):
        self.call(1, addr, value)


class Peer:
    port = "simulated 115200 8N1"

    def __init__(self, dev):
        self.dev = dev

    def reset_input_buffer(self):
        self.dev.call(5)

    def flush(self):
        pass

    def write(self, data):
        for b in data:
            self.dev.call(3, value=b)
        return len(data)

    def read(self, count):
        return bytes(self.dev.call(2) for _ in range(count))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--shared', action='store_true',
                        help='also check shared control UART, CRC rejection and 100 ms timeout')
    args = parser.parse_args()
    files = sorted((HERE.parents[1] / 'rtl').rglob('*.v'))
    if not files:
        parser.error("Missing repository RTL sources")
    with tempfile.TemporaryDirectory() as d:
        binary = Path(d) / 'tb.vvp'
        subprocess.run(['iverilog', '-g2012', '-s', 'tb_serial_demo', '-o', binary,
                        HERE / 'tb_serial_demo.v', HERE.parent / 'serial_backend.v', *files],
                       check=True, cwd=d, timeout=120)
        with subprocess.Popen(['vvp', '-i', binary], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True, cwd=d) as proc:
            watchdog = threading.Timer(300, proc.kill)
            watchdog.start()
            try:
                dut = Sim(proc)
                dut.peer = Peer(dut)
                dut.write(0x1000, 3)
                for addr, value in [(0x120, 0x06000000), (0x121, 0), (0x108, 1 << 18),
                                    (0x320, 0x5a0), (0x320, 0x400), (0x304, 0x61)]:
                    try:
                        dut.write(addr, value)
                    except PermissionError:
                        continue
                    raise RuntimeError("physical route allowed a prohibited command")
                results = serial_test.run(dut)
                print(json.dumps(results, indent=2), flush=True)
                if not results['passed']:
                    raise RuntimeError("serial regression failed")
                if results['i2c_eeprom']['crc32'] != f"{zlib.crc32(bytes(range(32))):08x}":
                    raise RuntimeError("EEPROM data mismatch")
                if results['spi_flash']['jedec'] != '0x20BA18':
                    raise RuntimeError("Flash ID mismatch")
                dut.call(4)
                if proc.wait(timeout=5):
                    raise RuntimeError("testbench exit failure")
            finally:
                watchdog.cancel()
                if proc.poll() is None:
                    proc.kill()
        print('PASS APB, UART, SPI, I2C and simulated Flash/EEPROM', flush=True)
        if args.shared:
            subprocess.run(['iverilog', '-g2012', '-s', 'tb_shared', '-o', binary,
                            HERE / 'tb_shared.v', HERE.parent / 'serial_demo.v',
                            HERE.parent / 'serial_backend.v', HERE.parent / 'common/demo_bridge.v',
                            *files], check=True, cwd=d, timeout=120)
            shared = subprocess.run(['vvp', binary], check=True, cwd=d, timeout=600,
                                    stdout=subprocess.PIPE, text=True)
            if 'PASS shared UART' not in shared.stdout:
                raise RuntimeError(shared.stdout[-1000:])
            print(shared.stdout.strip())


if __name__ == '__main__':
    main()
