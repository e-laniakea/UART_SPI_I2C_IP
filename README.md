# UART_SPI_I2C_IP

[English](README.md) | [中文文档](README_CN.md)

## Vivado 2022.2 board demo

[Open serial_demo.xpr](demo/prj/serial_demo.xpr) · [Build and pinout](demo/README.md) · [Measured groups](demo/measurements/groups.csv) · [Case data](demo/measurements/comparison.csv)

Clone the full repository and open `demo/prj/serial_demo.xpr` for the DaVinci Pro A7-A 35T (`xc7a35tfgg484-2`, 50 MHz). To rebuild in batch mode, run `vivado -mode batch -source build.tcl` inside `demo`. Run `python -B demo/sim/check.py` from the repository root for the local backend test.

Nine regression images produced 5,828 matching records, including 360 UART glitch cases, 100 mixed-rate I²C cases and 2,728 SPI checks. Baud sweeps use an on-chip peer. [Regression setup](demo/STANDALONE.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#directory-structure)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#verification--coverage)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20OOC-EA580C.svg)](#artix-7-ooc-synthesis)

Synthesizable Verilog-2001 **UART, SPI master/slave and I2C master/slave** IP cores share an AMBA APB3 register interface. Each peripheral can be used alone or through the five-slot subsystem. The results below cover digital verification and out-of-context (OOC) synthesis.

[SPI and I²C board comparison](demo/measurements/bus_comparison.csv) · [Changes and reproduction](demo/rev4/README.md)

SCLK settles one clock before CS after a polarity change. An I²C reader that sends NACK and samples ACK reports arbitration loss and releases both lines. Interfaces are unchanged. All 2,728 SPI and 171 I²C cases matched on FPGA, including 328 added boundary cases. Flash and EEPROM reads are listed separately.

[UART measurements](demo/measurements/comparison.csv) · [Pre-fix edge cases](tb/edge_review/README.md)

## IP Core Summary

| Core | Interface | Capabilities | Artix-7 LUTs / FFs | Est. Fmax | Stmt / Branch / FSM State Cov |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16x 3-sample RX, 5-8b, parity/stop, BIT loopback, error counters, timeout | 491 / 322 | 137.16 MHz | 90.0% / 91.9% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI M | 4 `(CPOL,CPHA)` modes, 8/16/32b, MSB/LSB, 1-8 CS, `cs_hold`, BIT loopback | 369 / 257 | 147.51 MHz | 98.4% / 95.1% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI S | 4 modes, direct MISO release, CS timeout, TX underrun and abort detection | 325 / 221 | 142.25 MHz | 95.1% / 93.6% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + Open-Drain | Std/Fast/Fm+, cmd FIFO, ReSTART, stretch wait, `arb_lost`, `bus_timeout` | 811 / 348 | 130.77 MHz | 97.4% / 94.0% / — |
| **`i2c_slave_apb_top`** | APB3 + Open-Drain | 7-bit addr, 3-cycle filter, START/ReSTART/STOP, SCL stretch, timeout | 389 / 213 | 194.93 MHz | 84.0% / 87.5% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b addr) | Integrates all 5 cores (`0x000..0x4FF`) + `pslverr` + `irq_vec[4:0]` | 2397 / 1353 | 130.77 MHz | 93.5% / 93.1% / 100.0% |

All 6 tops synthesize with `0` Block RAMs and `0` inferred latches on Artix-7 (`xc7a35tcpg236-1`).

## Features

- Datapaths and state machines run on `clk`. UART uses a one-cycle `tick_16x` enable and majority voting. I2C uses split open-drain pins and a three-sample consensus filter by default.
- The common [APB register bank](rtl/common/serial_apb_regs.v) handles reset, FIFO strobes, interrupts and register access. With the default reset bridge, reset asserts asynchronously and releases synchronously. An early ACCESS waits with `PREADY=0` on the selected peripheral. Hold the request stable until the first ready edge.
- The six protocol state machines use explicit one-hot encodings with minimum Hamming distance two. An illegal encoding takes the recovery branch to idle and latches `STATUS[23]`. This check covers the encoded state registers. It does not protect payload data, counters or every multi-bit upset.

Layered diagrams and CSR bitfields are in [`docs/do254/HDD_ARCHITECTURE.md`](docs/do254/HDD_ARCHITECTURE.md).

## APB3 Register Map

The subsystem uses `paddr[11:0]`. Base addresses are `0x000` UART, `0x100` SPI master, `0x200` SPI slave, `0x300` I2C master and `0x400` I2C slave. Unmapped slots (`0x500..0xFFF`) return `PSLVERR=1`.

| Offset | Register | Access | Summary |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | Core ID (`0x55410100`, `0x53500100`, `0x53530100`, `0x49320100`, `0x49530100`) |
| `0x04` | `CTRL` | RW | `[0]` enable, `[1]` TX flush, `[2]` RX flush, `[3]` loopback, `[4]` clear counters, `[5]` mode option, `[6]` I2C master bus-clear request |
| `0x08` | `CFG` | RW | Baud/prescale divider and frame, polarity, or slave address bits |
| `0x0C` | `STATUS` | RO | `[1:0]` busy flags, `[9:2]` FIFO watermarks, `[23:16]` sticky errors (`[23]` = `fsm_err`) |
| `0x10` | `ERR_CLR` | W1C | Bit `n` clears `STATUS[16+n]`. A simultaneous error takes priority over clearing. |
| `0x14` | `IRQ_EN` | RW | Interrupt enable mask (`[7]` err, `[6]` idle/to, `[5:0]` FIFO watermarks) |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` raw IRQs, `[7:0]` masked IRQs |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | TX FIFO push. I2C master uses `{cmd[12:8], data[7:0]}` or the standalone `0x2000` bus-clear token. |
| `0x24` | `RX_DATA` | RO | RX FIFO pop |
| `0x28` | `ERR_CNT` | RO | Saturating 16-bit error counters |
| `0x2C` | `TIMEOUT` | RW | 32-bit threshold in `clk` cycles. Reset value zero disables normal monitoring. |

## Integration and recovery

### UART

UART uses D in `CFG[15:0]` and F in `CFG[28:21]`. The average rate is `f_clk / (16 × (D + 1 + F/256))`. F=0 retains the original divider. Keep bits 29 and 30 zero. RX checks both stops when bits 31 and 20 are set together. A low first stop raises a framing error and waits for high. A missing second stop discards the frame and rechecks the potential start at that position. Change the divider only when idle.

Clearing `CTRL[0]` lets TX complete the current frame and blocks the next load. RX returns to idle. Queued bytes remain available after re-enable unless flushed. A flush wins over loading the FIFO head. In BIT mode (`CTRL[3]`), the internal TX path is selected **after** external RX synchronization. Allow for the shorter internal loopback latency.

With unread RX data and no new frame or read, `TIMEOUT=N` raises `STATUS[22]` after N enabled idle clocks. Drain or flush RX, then write `ERR_CLR=0x40`. If data remains unread, the event can recur every N clocks.

### SPI

- The master accepts 1–8 CS outputs. A pending transfer with `CFG[21:19] >= NUM_CS` leaves all CS pins high, retains the queued word and sets `STATUS[22]`. Correct the selection or disable and flush TX before writing `ERR_CLR=0x40`.
- For external MISO, the half-period is `1 + max(CFG[15:0], SYNC_STAGES)` clocks. This floor covers the synchronizer only. Include slave output and board delays in the divider choice. The two-stage master/slave pair uses a divider of at least 5. BIT retains the requested divider, including 0 and 1.
- Mode and bit order stay fixed while selected. The master also holds the divider and loopback choice. With `CTRL[5]` set, a burst ends at a word boundary on disable, release of hold, a changed CS target or an empty/flushed TX queue. The slave enables MISO after synchronized selection and releases it directly on raw CS deassertion. Constrain that output-disable path at integration.
- Both APB cores now use `TIMEOUT` as a continuous CS-low budget, including inter-word gaps. On expiry, `STATUS[21]` latches and the incomplete word is discarded. The master deasserts CS and observes the exit interval. The slave releases MISO and waits for synchronized deselection before rearming. Clear with `ERR_CLR=0x20`. Direct users of `spi_master_core` and `spi_slave_core` keep the original ports with timeout disabled. Their `_ext` variants accept `timeout_cycles`.

### I2C

| At 50 MHz, default sync/filter | `CFG[15:0]` | Nominal unstretched SCL period | Low / high |
|---|---:|---:|---:|
| Standard | 124 | 10 µs | 5 / 5 µs |
| Fast | 30 | 2.5 µs | 1.3 / 1.2 µs |
| Fast-mode Plus | 12 | 1 µs | 0.5 / 0.5 µs |

The master uses separate low/high, START, STOP and bus-free counts. Values below 12 use 12. Recheck timing for other clocks, filters and line rise times. The slave acknowledges an RX byte only if the FIFO accepted it, including the last available slot. After TX starvation with stretching enabled, it sets SDA 13 clocks before releasing SCL.

- The first command needs START. READ and WRITE are mutually exclusive. NACK-on-read requires READ. Invalid commands set `STATUS[19]` (`ERR_CLR=0x08`). A malformed continuation triggers STOP cleanup.
- `STATUS[0]` indicates local activity. `STATUS[1]` tracks START through STOP, including another master's transaction. Disable releases both lines. With a nonzero watchdog, command starvation attempts STOP and records one timeout even if cleanup stalls. Master timeout sets `STATUS[18]`, slave stretch timeout sets `STATUS[20]`. After a local failure with both lines high, disable, flush pending TX and clear the timeout or FSM flag while idle. A peer's observed START remains protected.
- Queue `TX_DATA=0x2000` as a standalone bus-clear command between transactions. With the master idle and TX empty, `CTRL=0x61` is a shortcut that sets enable and stop-on-NACK and pulses bit 6. Keep TX flush low. The core rejects a low SCL or a known peer transfer. It clocks up to nine pulses, then issues STOP when SDA releases, or reports timeout if SDA stays low. Recovery waits use a 50,000-clock fallback when `TIMEOUT=0`.

## Directory Structure

```text
UART_SPI_I2C_IP/
├── rtl/
│   ├── common/                  # serial_apb_regs, synchronizers, filter and FIFO
│   ├── uart/                    # uart_baud_gen, uart_tx, uart_rx, uart_core, uart_apb_top
│   ├── spi/                     # spi_master_{core,apb_top}, spi_slave_{core,apb_top}
│   ├── i2c/                     # i2c_master_{core,apb_top}, i2c_slave_{core,apb_top}
│   └── serial_subsys_apb_top.v  # 5-core integrated APB3 subsystem
├── constraints/                 # serial_ip_timing.xdc
├── tb/
│   ├── common/apb_bfm.sv        # APB3 master tasks + protocol assertions
│   ├── unit/                    # Seven directed suites including timing and fault injection
│   ├── formal/                  # Assertions for shared building blocks
│   └── uvm/                     # UVM 1.2 env, scoreboard, coverage & serial_subsys_test
├── bench/                       # Vivado OOC synth script + report parser/plotter
├── scripts/                     # Simulation, synthesis, netlist checks, formal and mutation tests
├── results/                     # Coverage, OOC metrics and verification summaries
└── docs/
    ├── do254/                   # HRD, HDD (EN/CN), HVP, HRVM, CODING_STANDARD
    └── images/                  # artix7_resources_fmax.png
```

## Verification & Coverage

All eight suites in the [ModelSim SE-64 10.5 regression](scripts/run_sim.ps1) [passed](results/regression.txt). The three protocol benches also inject illegal state encodings.

| Suite | What it checks |
|---|---|
| `tb_uart` | 5–8 bits, parity, one/two stops, BIT, bursts, ±2.08% baud offset, glitches, framing and break |
| `tb_spi` | Four modes, both bit orders, CS hold, fast BIT, underrun and premature deselection |
| `tb_i2c` | Repeated START, stretching, RX capacity, NACK, arbitration loss, queue purge and timeout recovery |
| `tb_i2c_recovery` | Pin timing, malformed commands, blocked STOP, bus clear, peer protection and disable |
| `tb_uart_spi_limits` | UART completion and restart, 64 CS combinations, divider floor, timeout, W1C, target changes and MISO release |
| `tb_bus_timing` | First APB write after reset, 1 ns SPI jumper, I2C low, START hold and STOP setup times |
| `tb_serial_edges` | Eight CS pins, flush on enable, external SPI loop, UART disable, I2C starvation and stretch release |
| `serial_uvm_tb` | UVM 1.2 APB agent and scoreboard, 24 subsystem transactions, 100.00% APB functional coverage |

The [per-file coverage report](results/coverage_summary.txt) gives statements **93.5%** (852/911), branches **93.1%** (499/536), states **100.0%** (26/26), transitions **68.3%** (41/60). Individual rows count protocol files only. The subsystem row includes common files. ModelSim extracted five FSMs. A dash marks the unreported I2C master FSM. See the [simulation log summary](results/regression.txt).

### Additional protocol UVM regression

The [boundary UVM test](tb/uvm_edges/bus_edges.sv) adds 280 SPI and 48 I²C cases. Each trace was compared on the FPGA in three passes. See the [case data](demo/measurements/bus_comparison.csv).

The baseline comprises seven directed benches and one subsystem UVM test. Its APB coverage counts slot, direction, IRQ categories and the defined cross. On 2026-12-12 three additional UVM tests passed 240 UART, 2448 SPI and 123 I²C combinations at 50 MHz. See [scope and reproduction](tb/uvm_matrix/README.md) and the [Simulation records](results/bus_matrix) for the reference CSV files.

[UART measurements](demo/measurements/comparison.csv) · [UART configuration and results](demo/rev4/README.md) · [Pre-fix SPI and I²C findings](tb/edge_review/README.md)

All 504 nominal configurations passed simulation and in-fabric replay at 50 MHz. The paired CH340 settings passed all three trials in 480 configurations. The driver refused all 24 formats at 3125000 baud. With nominal divider settings, 442 configurations passed all three trials.

## Artix-7 OOC Synthesis

Vivado 2022.2 synthesizes all six tops for `xc7a35tcpg236-1` at `100 MHz` (`10.0 ns`). See [hardware metrics](results/hardware_metrics.csv). The Fmax estimates use synthesis slack. Verify routed timing and provide board-specific I/O delays before choosing a clock rate.

The [XDC](constraints/serial_ip_timing.xdc) limits asynchronous input exceptions to external pins driving the first synchronizer stage, plus reset to the reset bridge. Later stages and internal loopback stay timed. Inspect the generated `*.check.rpt` and `*.exceptions.rpt` in `build/synth_reports` for the selected top.

After synthesis, [check_fsm.py](scripts/check_fsm.py) checks one-hot state and error storage and uses Icarus with UNISIM to force single-bit flips at state outputs in the subsystem functional netlist. All [294 injections](results/fsm_netlist.txt) passed the idle recovery, `STATUS[23]` and W1C checks. Other datapath registers remain idle. These trials exercise state decoding without replaying each in-flight transaction.

[Yosys SAT induction](results/formal_summary.txt) covers reset release, input synchronization and filtering at two/three stages, plus 8-bit FIFOs of depth 4 and 16. The [mutation tests](results/mutation_summary.txt) found reachable counterexamples within ten sampled steps for 14/14 selected changes to temporary copies of the shared blocks. These are digital checks. They exclude analog metastability, board delays and full-protocol proofs.

Subsystem setup and hold slack measured +2.353 ns and +0.130 ns. The OOC check lists 55 inputs and 52 outputs without board delay constraints.

![Artix-7 OOC resource and Fmax summary](docs/images/artix7_resources_fmax.png)

## Quick Start

Use ModelSim SE-64, Vivado 2022.2, Icarus Verilog and Python 3.9 or later (`numpy`, `matplotlib`). The formal and mutation tests also need Yosys or `yowasp-yosys`.

```powershell
.\scripts\check_cleanroom.ps1   # Clean-room token scan + Markdown check + iverilog -Wall
.\scripts\run_sim.ps1           # Eight ModelSim suites and merged vcover report
.\scripts\run_synth.ps1         # OOC synthesis, PNG/CSV and subsystem FSM checks
python scripts/run_formal.py    # SAT induction on shared RTL blocks
python scripts/run_mutation.py  # Fault sensitivity of the same assertions
```

## Documentation

- [Hardware Requirements Document (HRD)](docs/do254/HRD_REQUIREMENTS.md)
- [Hardware Design Description (HDD EN)](docs/do254/HDD_ARCHITECTURE.md) | [中文架构 (HDD CN)](docs/do254/HDD_ARCHITECTURE_CN.md)
- [Hardware Verification Plan (HVP)](docs/do254/HVP_VERIFICATION_PLAN.md)
- [Hardware Requirements Verification Matrix (HRVM)](docs/do254/HRVM_TRACEABILITY.md)
- [DO-254 RTL Coding Standard](docs/do254/CODING_STANDARD.md)

## References

1. RTCA DO-254 / EUROCAE ED-80, *Design Assurance Guidance for Airborne Electronic Hardware*, 2000.
2. ARM Ltd., *AMBA 3 APB Protocol Specification v1.0 (IHI 0024B)*.
3. NXP Semiconductors, *UM10204: I2C-bus Specification and User Manual*, Rev. 7.0, 2021.
4. Motorola, *M68HC11 Reference Manual (SPI Section 8)*.
5. C. E. Cummings, *"Clock Domain Crossing (CDC) Design & Verification Techniques Using SystemVerilog"*, SNUG Boston, 2008.

## License

[MIT License](LICENSE)
