"""Register transactions for the isolated wire-level simulation."""
import time
import zlib

UART, SPI_M, SPI_S, I2C_M, I2C_S = range(0, 0x500, 0x100)
CTRL, CFG, STATUS, CLEAR, MASK, IRQ, LEVEL, TX, RX, COUNT, TIMEOUT = range(4, 0x30, 4)
ROUTE, IRQ_VECTOR = 0x1000, 0x1004
IDS = (0x55410100, 0x53500100, 0x53530100, 0x49320100, 0x49530100)
# The V4.2 schematic shows N25Q128. Keep replacement BOM matches explicit.
FLASH_IDS = {
    0x20BA18: "Micron N25Q128-class (schematic)",
    0x20BB18: "Micron 128 Mbit",
    0xEF4018: "Winbond W25Q128-class",
    0xEF7018: "Winbond W25Q128-class",
    0xC84018: "GigaDevice GD25Q128-class",
    0xC22018: "Macronix 128 Mbit",
    0x0B4018: "XMC 128 Mbit",
    0x684018: "Boya 128 Mbit",
}


def check(cond, msg):
    if not cond:
        raise ValueError(msg)


def select(dev, mode):
    # A route write clears all five cores and their pending command FIFOs.
    dev.write(ROUTE, mode)
    check(dev.read(ROUTE) == mode, f"route {mode} readback failed")


def status(dev, base, expected=0):
    value = dev.read(base + STATUS)
    flags = (value >> 16) & 0xff
    if flags != expected:
        details = ""
        if base == I2C_M:
            details = " " + ", ".join(s for bit, s in enumerate(
                ["NACK", "ARB_LOST", "TIMEOUT", "CMD", "TX_OVF", "RX_OVF", "RX_UDF", "FSM"]
            ) if flags & (1 << bit))
        raise ValueError(f"IP 0x{base:03x} status=0x{value:08x}{details}, expected flags=0x{expected:02x}")
    return value


def wait(dev, base, n, expected=0):
    deadline = time.monotonic() + getattr(dev, 'poll_timeout', 1.5)
    while True:
        level = dev.read(base + LEVEL)
        raw = dev.read(base + STATUS)
        if not (raw & 3) and (level >> 16) == 0:
            if (raw >> 16) & 0xff != expected:
                status(dev, base, expected)
            if (level & 0xffff) == n:
                return
        if time.monotonic() >= deadline:
            raise TimeoutError(f"IP 0x{base:03x} status=0x{raw:08x}, TX/RX=0x{level:08x}, expected 0/{n}")


def read_words(dev, base, n):
    wait(dev, base, n)
    words = [dev.read(base + RX) for _ in range(n)]
    check(dev.read(base + LEVEL) == 0, "extra data left in FIFO")
    status(dev, base)
    return words


def apb(dev):
    select(dev, 0)
    ids = [dev.read(i << 8) for i in range(5)]
    check(tuple(ids) == IDS, f"bad APB IDs: {ids}")
    for i in range(5):
        base = i << 8
        dev.write(base + MASK, 1)  # empty TX
        check(dev.read(base + IRQ) & 0xff == 1, f"IRQ mask mismatch at {base:#x}")
        check(dev.read(IRQ_VECTOR) == (1 << i), f"IRQ vector mismatch at {base:#x}")
        dev.write(base + MASK, 0)
        check(dev.read(IRQ_VECTOR) == 0, "IRQ stayed asserted")
    return {"ip_ids": [f"0x{x:08X}" for x in ids], "irq_vectors": 5}


def uart_bit(dev):
    select(dev, 0)
    data = bytes.fromhex("00 ff 55 aa 81 7e 08 40 c3 35 a9 5a")
    dev.write(CFG, 0x3001a)
    for x in data:
        dev.write(TX, x)
    dev.write(CTRL, 9)
    check(bytes(read_words(dev, UART, len(data))) == data, "UART internal loop mismatch")
    return {"bytes": len(data), "mode": "internal BIT"}


def uart_peer(dev):
    peer = dev.peer
    select(dev, 0)
    dev.write(CFG, 0x3001a)
    peer.reset_input_buffer()
    # The simulated peer receives an identity challenge before the duplex test.
    challenge = bytes.fromhex("a5 00 55 c3 3c ff 81 7e 5a 10 0d 0a")
    for b in challenge:
        dev.write(TX, b)
    dev.write(CTRL, 1)
    actual = peer.read(len(challenge))
    check(actual == challenge, f"UART2 identity check failed ({len(actual)} bytes), PC TX skipped")
    wait(dev, UART, 0)
    total_tx, total_rx = len(challenge), 0
    for block in range(16):
        # All byte values in each direction, in full 16-byte FIFO bursts.
        out = bytes(range(16 * block, 16 * block + 16))
        data = bytes(255 - v for v in out)
        dev.write(CTRL, 0)
        for b in out:
            dev.write(TX, b)
        check(dev.read(LEVEL) == 16 << 16, f"TX preload failed, block {block}")
        dev.write(CTRL, 1)
        check(peer.read(16) == out, f"UART2 FPGA -> host mismatch in block {block}")
        total_tx += 16
        check(peer.write(data) == 16, "UART2 PC short write")
        peer.flush()
        rx = bytes(read_words(dev, UART, 16))
        check(rx == data, f"UART2 host -> FPGA mismatch in block {block} ({rx.hex()})")
        total_rx += 16
    check(dev.read(COUNT) == 0, "UART parity or framing error counter nonzero")
    return {"port": peer.port, "format": "115200 8N1", "fpga_tx": total_tx, "fpga_rx": total_rx}


def spi_pair(dev):
    select(dev, 0)
    for mode in range(8):
        src = 0x9a810b7e ^ (mode * 0x11111111)
        reply = 0x6401f59c ^ mode
        dev.write(SPI_M + CTRL, 0)
        dev.write(SPI_S + CTRL, 0)
        dev.write(SPI_M + CFG, (mode << 16) | 9)
        dev.write(SPI_S + CFG, (mode << 16) | 0xffff)
        dev.write(SPI_S + TX, reply)
        dev.write(SPI_S + CTRL, 1)
        dev.write(SPI_M + TX, src)
        dev.write(SPI_M + CTRL, 1)
        check(read_words(dev, SPI_M, 1) == [reply], f"SPI internal MISO mode bits {mode}")
        check(read_words(dev, SPI_S, 1) == [src], f"SPI internal MOSI mode bits {mode}")
    return {"mode_order_pairs": 8, "bits_per_transfer": 32, "sclk_hz": 2500000}


def flash(dev):
    select(dev, 1)
    observed = []
    for div in (49, 24):
        dev.write(SPI_M + CFG, div)
        dev.write(SPI_M + TIMEOUT, 50000)
        dev.write(SPI_M + CTRL, 1)
        for _ in range(4):
            dev.write(SPI_M + TX, 0x9f000000)
            observed.append(read_words(dev, SPI_M, 1)[0] & 0xffffff)
    ident = observed[0]
    check(len(set(observed)) == 1, f"unstable JEDEC IDs: {[hex(n) for n in observed]}")
    check(ident in FLASH_IDS, f"unrecognized repeated JEDEC ID 0x{ident:06X} (check board BOM and CS/CCLK)")
    return {"jedec": f"0x{ident:06X}", "device": FLASH_IDS[ident], "reads": len(observed),
            "sclk_hz": [500000, 1000000], "opcode": "0x9F"}


def i2c_txn(dev, div, commands):
    dev.write(I2C_M + CTRL, 0)
    dev.write(I2C_M + TIMEOUT, 500000)
    dev.write(I2C_M + CFG, div)
    for cmd in commands:
        dev.write(I2C_M + TX, cmd)
    check(dev.read(I2C_M + LEVEL) == len(commands) << 16, "I2C queue preload failed")
    dev.write(I2C_M + CTRL, 0x21)


def i2c_pair(dev):
    select(dev, 0)
    dev.write(I2C_S + CFG, 0x52)
    dev.write(I2C_S + CTRL, 0x21)
    for div in (124, 30, 12):
        msg = [div, 0x41, 0x00]
        respond = [0x55, div, 0xff, 0xc3]
        for b in respond:
            dev.write(I2C_S + TX, b)
        i2c_txn(dev, div, [0x5a4] + [0x400 | b for b in msg] +
                [0x5a5, 0x200, 0x200, 0x200, 0x1a00])
        check(read_words(dev, I2C_M, 4) == respond, f"I2C repeated-start read at divider {div}")
        check(read_words(dev, I2C_S, 3) == msg, f"I2C slave write at divider {div}")
    # Only the isolated internal bus receives this intentional missing address.
    i2c_txn(dev, 124, [0xda6])
    wait(dev, I2C_M, 0, 1)
    check(dev.read(I2C_M + COUNT) == 1, "expected one NACK")
    dev.write(I2C_M + CLEAR, 1)
    status(dev, I2C_M)
    return {"repeated_starts": 3, "nominal_scl_hz": [100000, 400000, 1000000], "nack_w1c": True}


def eeprom(dev):
    select(dev, 2)
    # Address 0x50 + read bit, seven ACK reads and a final NACK + STOP.
    # A sequential read advances the volatile address counter. The EEPROM
    # contents are never modified. Only a digest is retained for diagnostics.
    data = bytearray()
    for div in (249, 124):
        for _ in range(2):
            i2c_txn(dev, div, [0x5a1] + [0x200] * 7 + [0x1a00])
            data.extend(read_words(dev, I2C_M, 8))
            check(dev.read(I2C_M + COUNT) == 0, "EEPROM NACK or timeout")
    return {"addr7": "0x50", "nominal_scl_hz": [50000, 100000], "bytes": len(data),
            "acked_reads": 4, "crc32": f"{zlib.crc32(data):08x}", "known_contents": False}


def run(dev):
    result = {"passed": True}
    for name, fn in (("apb", apb), ("uart_bit", uart_bit), ("uart_peer", uart_peer),
                     ("spi_pair", spi_pair), ("i2c_pair", i2c_pair),
                     ("spi_flash", flash), ("i2c_eeprom", eeprom)):
        try:
            result[name] = {"passed": True, **fn(dev)}
        except Exception as exc:
            result[name] = {"passed": False, "error": str(exc)}
            result["passed"] = False
    try:
        select(dev, 0)
    except Exception as exc:
        result.update(passed=False, cleanup_error=str(exc))
    return result
