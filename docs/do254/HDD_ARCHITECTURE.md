# Hardware design description (HDD) — serial subsystem

## Additional checks, 2026-12-12

**UART-RX-START** · `uart_rx` rejects a false start after two high votes at count 7 or 8 and accepts a subsequent falling edge. Check payload, depth, flags and counters.

**I2C-M-SYNC** · `i2c_master_core` samples at the end of the shared high phase and follows a joint repeated START. The losing controller releases SCL/SDA without an extra STOP. Exercise address, payload and read-response arbitration.

See [UVM stimuli](../../tb/rev4/traces.sv) and [reproduction and evidence](../../demo/rev4/README.md). Ports and register definitions are unchanged.

[中文版](HDD_ARCHITECTURE_CN.md) · [Requirements](HRD_REQUIREMENTS.md) · [Verification](HRVM_TRACEABILITY.md)

## APB3 integration

Five standalone wrappers retain their ports and use the same `serial_apb_regs` block for address decoding, masks, reset values, FIFO strobes, W1C and interrupt logic. In `serial_subsys_apb_top`, `paddr[11:8]` selects a slot and `irq_vec[4:0]` maps bit 0 to slot 0 through bit 4 to slot 4. `irq_any` is the OR of those five outputs.

| Slot base | Device | IP_ID | CTRL reset | CFG reset |
|---|---|---|---|---|
| `0x000` | UART | `0x55410100` | `0x00` | `0x0003001A` |
| `0x100` | SPI master | `0x53500100` | `0x00` | `0x00000004` |
| `0x200` | SPI slave | `0x53530100` | `0x00` | `0x0000FFFF` |
| `0x300` | I2C master | `0x49320100` | `0x20` | `0x0000007C` |
| `0x400` | I2C slave | `0x49530100` | `0x20` | `0x00000050` |

The default `RESET_SYNC_EN=1` bridge asserts reset asynchronously and releases it on `clk`. The subsystem shares one release across the five slots. Standalone wrappers use their local bridge. When bypassing it with `RESET_SYNC_EN=0`, supply a reset already released synchronously to `clk`.

A selected device holds `pready` low during local reset. Keep an APB access stable until `psel && penable && pready`, then end the access. This prevents loss of the first write and premature FIFO pops. Normal accesses have zero wait states. Unselected devices return ready. Use word-aligned offsets. The decoder ignores bits 1 and 0. Unmapped words and slots assert `pslverr`.

## Register map

| Offset | Name | Access | Semantics |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | Device identifier above |
| `0x04` | `CTRL` | RW + pulses | Bit 0 enables. Bits 1, 2 and 4 pulse TX flush, RX flush and counter clear. Bit 3 selects UART or SPI master internal loopback. Bit 5 selects SPI master CS hold, I2C master STOP on NACK or I2C slave stretching. Bit 6 requests I2C master bus clear. |
| `0x08` | `CFG` | RW | Device fields below |
| `0x0C` | `STATUS` | RO | Bit 0 busy (UART TX), bit 1 UART RX busy or I2C master bus active. Bits 2 through 9 in order are TX empty, TX full, RX empty, RX full, TX almost full, TX almost empty, RX almost full, RX almost empty. Bits 16 through 23 are sticky errors. |
| `0x10` | `ERR_CLR` | W1C | Write bit `i` in the low byte to clear `STATUS[16+i]`. A concurrent error event wins. |
| `0x14` | `IRQ_EN` | RW | Low byte enables IRQ sources. Reset mask is zero. |
| `0x18` | `IRQ_STAT` | RO | Raw sources in `[15:8]`, masked sources in `[7:0]`. Any masked source asserts IRQ. |
| `0x1C` | `FIFO_LVL` | RO | TX count `[31:16]`, RX count `[15:0]` |
| `0x20` | `TX_DATA` | WO | Enqueue the low byte, SPI word or I2C master command. A full FIFO rejects the write. |
| `0x24` | `RX_DATA` | RO | Read and pop the FIFO head. Empty reads return zero and raise RX underflow. |
| `0x28` | `ERR_CNT` | RO | Saturating 16-bit counters in the table below |
| `0x2C` | `TIMEOUT` | RW | 32-bit threshold in `clk` cycles. Zero at reset disables ordinary timeouts. See the I2C cleanup exception below. |

`CTRL` writes replace persistent fields. Preserve enable and mode bits when issuing pulses. Pulses read back as zero. A FIFO flush clears buffered data and takes priority over simultaneous queue operations. It does not rewind a frame already in the serializer.

The raw IRQ byte in ascending bit order represents TX empty, TX space, RX available, RX full, RX almost full, TX almost empty, UART RX timeout or other core idle, and any sticky error.

| Device | Errors in ascending order from `STATUS[16]` to `STATUS[22]` | `ERR_CNT[31:16]` / `[15:0]` |
|---|---|---|
| UART | parity, frame, break, TX overflow, RX overflow, RX underflow, RX timeout | frame / parity |
| SPI master | TX overflow, RX overflow, RX underflow, reserved, reserved, CS timeout, invalid CS | zero / RX overflow |
| SPI slave | TX overflow, RX overflow, RX underflow, TX underrun, abort, CS timeout, reserved | RX overflow / TX underrun |
| I2C master | NACK, arbitration loss, timeout, invalid command, TX overflow, RX overflow, RX underflow | timeout / NACK |
| I2C slave | TX overflow, RX overflow, RX underflow, TX underrun, timeout, reserved, reserved | timeout / TX underrun |

`STATUS[23]` reports the respective FSM error on every device. All six protocol FSMs use explicit one-hot states. A single state-bit flip changes a legal word to zero-hot or multi-hot. The default case returns to idle and signals the error when evaluated. These checks exclude data, control and multi-bit upsets. See the [verification plan](HVP_VERIFICATION_PLAN.md) for test boundaries.

## UART

UART uses D in `CFG[15:0]` and F in `CFG[28:21]`. The average rate is `f_clk / (16 × (D + 1 + F/256))`. F=0 retains the original divider. Keep bits 29 and 30 zero. RX checks both stops when bits 31 and 20 are set together. A low first stop raises a framing error and waits for high. A missing second stop discards the frame and rechecks the potential start at that position. Change the divider only when idle.

Bits 17 through 16 select 5–8 data bits. Bits 18, 19 and 20 select parity enable, odd parity and two TX stops. The format is latched at each start edge. RX is synchronized before loopback selection. The vote samples ticks 7, 8 and 9 after the falling start edge, repeating every 16 ticks.

Clearing enable stops RX and allows the current TX frame to finish, including its stop bits. Queued bytes wait for re-enable. With RX nonempty and enabled, the idle timer counts consecutive cycles without a valid RX event, read or flush. The threshold raises `STATUS[22]` and raw IRQ bit 6. Drain the FIFO before clearing the flag to prevent another timeout.

## SPI

When registered SCLK differs from the requested CPOL, the idle master keeps all CS lines high and updates SCLK. Selection and TX FIFO pop are deferred by one clock. A transfer that keeps the same CS asserted retains its active frame configuration.

Both roles support 8, 16 or 32 bits. `CFG[16]`, `[17]` and `[18]` select CPOL, CPHA and LSB-first. In slave mode `CFG[15:0]` is the underrun fill word, truncated to 8 bits or duplicated for 32 bits. The slave samples synchronized CS, SCLK and MOSI with `clk`. Raw CS high additionally disables MISO immediately through the output-enable path.

The master uses `CFG[21:19]` to select one of `NUM_CS=1..8` outputs. An invalid index leaves all CS high, retains the queued word and sets `STATUS[22]`. Correct the selection and clear the error. Holding CS requires another pending word for the same target. A target change inserts an inactive CS interval.

For external MISO the half-period in clocks is `1 + max(CFG[15:0], SYNC_STAGES)`. Internal loopback uses `1 + CFG[15:0]`. Allow additional margin for slave response, pad and board delay. A nonzero `TIMEOUT` limits a continuous CS assertion including gaps. The master releases CS on expiry. The slave releases MISO and waits for deselection before rearming. Both set `STATUS[21]`. The original `spi_master_core` and `spi_slave_core` ports remain available with timeout tied to zero. APB wrappers use the extended implementations.

## I2C

Check arbitration on transmitted bits and on the read response bit. A reader that releases SDA for NACK and samples a low sets `STATUS[17]` and releases SCL and SDA without generating STOP. Retain received data and discard queued continuations through the failed transaction’s STOP. A subsequent independent START waits for the bus to become free. Clear the flag with `ERR_CLR=0x02`.

The split open-drain outputs always drive zero when enabled. A high `oe_n` releases the line. Both inputs pass through synchronization and a registered consensus filter. The slave matches `CFG[6:0]`, acknowledges received data only when accepted by the FIFO and sets up the first data bit before releasing a stretch. With no TX data, enabled stretching waits for a byte or a timeout. With stretching disabled it sends `0xFF` and flags underrun.

The master uses `CFG[15:0]` as a timing preset with a minimum effective value of 12. At 50 MHz with default synchronization, filtering and ideal lines, use 124, 30 or 12 for nominal 100 kHz, 400 kHz or 1 MHz. The timing generator assigns separate low, high, START, STOP and bus-free intervals. Recheck actual pin timing when clock, filtering, pull-ups or line capacitance change.

Command fields are `TX_DATA[7:0]` payload, bit 8 START or repeated START, 9 READ, 10 WRITE, 11 STOP and 12 NACK after READ. Begin a transaction with START. READ and WRITE are mutually exclusive. Set bit 12 only with READ. Invalid combinations raise `STATUS[19]`. The master monitors bus ownership, waits for filtered SCL and handles arbitration loss by releasing both lines. A missing continuation can trigger one timeout followed by a cleanup STOP. A stalled cleanup for the same missing command must not double-count the event.

### Explicit bus clear

1. Confirm the controller can attempt recovery. For the APB shortcut, wait for local idle and an empty TX FIFO. Write `CTRL=0x61` to keep STOP on NACK and enable set while pulsing bit 6. This injects `0x2000` once. The pulse is ignored while busy, while TX is nonempty, during TX flush or when bit 0 of the same write is zero. Other writable control fields still take effect.
2. Alternatively enqueue the exact standalone token `TX_DATA=0x2000`. It must reach the command engine at a transaction boundary. Low SCL or a known external transaction blocks clocking and raises `STATUS[19]`. Clearing a sticky flag does not grant ownership of a peer transfer.
3. The engine sends up to nine recovery clocks. If SDA releases, it generates STOP. Failure to release raises `STATUS[18]`. A zero `TIMEOUT` still applies a 50,000-cycle bound to waits during clear or cleanup. Wait for TX empty and local idle, then check bus activity and errors before retrying.
