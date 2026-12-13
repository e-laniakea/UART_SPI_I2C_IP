# UART_SPI_I2C_IP

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

Synthesizable Verilog-2001 UART, SPI master/slave, and I2C master/slave peripherals sharing a uniform AMBA APB3 register map. Each core can be instantiated standalone or accessed through the five-slot subsystem top (`serial_subsys_apb_top`), and the repository includes a Vivado 2022.2 Artix-7 35T board demo in [`demo/`](demo/README.md).

## IP Cores & Artix-7 OOC Synthesis

Synthesized out-of-context in Vivado 2022.2 targeting `xc7a35tcpg236-1` at 100 MHz (`10.0 ns`), with `0` Block RAMs and `0` inferred latches across all six tops ([`results/hardware_metrics.csv`](results/hardware_metrics.csv)). Subsystem routed/OOC timing slack is `+2.353 ns` setup and `+0.130 ns` hold.

| Core | Interface | Capabilities | Artix-7 LUTs / FFs | Est. Fmax | Stmt / Branch / FSM State Cov |
|---|---|---|---:|---:|---:|
| `uart_apb_top` | APB3 + TX/RX | 16x 3-sample RX, 5–8b, parity/stop, BIT loopback, timeout | 491 / 322 | 137.16 MHz | 90.0% / 91.9% / 100.0% |
| `spi_master_apb_top` | APB3 + SPI M | 4 `(CPOL,CPHA)` modes, 8/16/32b, MSB/LSB, 1–8 CS, `cs_hold`, BIT | 369 / 257 | 147.51 MHz | 98.4% / 95.1% / 100.0% |
| `spi_slave_apb_top` | APB3 + SPI S | 4 modes, direct MISO release, CS timeout, TX underrun & abort detect | 325 / 221 | 142.25 MHz | 95.1% / 93.6% / 100.0% |
| `i2c_master_apb_top` | APB3 + Open-Drain | Std/Fast/Fm+, cmd FIFO, ReSTART, stretch wait, `arb_lost`, timeout | 811 / 348 | 130.77 MHz | 97.4% / 94.0% / — |
| `i2c_slave_apb_top` | APB3 + Open-Drain | 7-bit addr, 3-cycle filter, START/ReSTART/STOP, SCL stretch, timeout | 389 / 213 | 194.93 MHz | 84.0% / 87.5% / 100.0% |
| `serial_subsys_apb_top` | APB3 (12b addr) | Integrates all 5 cores (`0x000..0x4FF`) + `pslverr` + `irq_vec[4:0]` | 2397 / 1353 | 130.77 MHz | 93.5% / 93.1% / 100.0% |

![Artix-7 OOC resource and Fmax summary](docs/images/artix7_resources_fmax.png)

## Architecture & Protocol Notes

- All datapaths and FSMs run synchronously on `clk` behind a common [APB register bank](rtl/common/serial_apb_regs.v) and `do254_rst_sync` reset bridge (`PREADY=0` while in reset). Every protocol FSM uses one-hot encodings with minimum Hamming distance 2; illegal states recover to idle and latch `STATUS[23]`.
- UART uses 16x oversampling with 3-sample majority voting and a fractional baud generator (`CFG[15:0]` integer + `CFG[28:21]` fractional `/256`, updated when idle). Setting `CFG[31]` and `CFG[20]` together checks both stop bits; `CTRL[3]` enables internal loopback, and `TIMEOUT` flags unread idle RX data on `STATUS[22]`.
- SPI supports all four `(CPOL, CPHA)` modes, 1–8 chip selects (`STATUS[22]` flags out-of-range CS), `cs_hold` bursts (`CTRL[5]`), direct MISO release on raw CS deassertion, `TIMEOUT` CS-low watchdogs (`STATUS[21]`; external half-period `>= 1 + max(CFG[15:0], SYNC_STAGES)` clocks, raw `CFG[15:0]` kept in BIT mode). I2C uses split open-drain pins (`*_i`/`*_o`/`*_oe_n`), 3-cycle consensus filtering, `CFG[15:0]` values `124` / `30` / `12` at 50 MHz for 100k / 400k / 1M, clock stretching, arbitration detection, and a 9-clock bus-clear command (`TX_DATA=0x2000` or `CTRL=0x61`).

Full block diagrams, timing details, and CSR bitfields are documented in [`docs/do254/HDD_ARCHITECTURE.md`](docs/do254/HDD_ARCHITECTURE.md).

## APB3 Register Map

In `serial_subsys_apb_top`, `paddr[11:8]` decodes `0x000` UART, `0x100` SPI master, `0x200` SPI slave, `0x300` I2C master, and `0x400` I2C slave (`0x500..0xFFF` return `PSLVERR=1`).

| Offset | Register | Access | Summary |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | Core ID (`0x55410100`, `0x53500100`, `0x53530100`, `0x49320100`, `0x49530100`) |
| `0x04` | `CTRL` | RW | `[0]` enable, `[1]` TX flush, `[2]` RX flush, `[3]` loopback, `[4]` clear counters, `[5]` mode option, `[6]` I2C master bus-clear |
| `0x08` | `CFG` | RW | Baud/prescale divider and frame, polarity, or slave address bits |
| `0x0C` | `STATUS` | RO | `[1:0]` busy / bus active, `[9:2]` FIFO watermarks, `[23:16]` sticky errors (`[23]` = `fsm_err`) |
| `0x10` | `ERR_CLR` | W1C | Write 1 to clear corresponding `STATUS[23:16]` bit |
| `0x14` | `IRQ_EN` | RW | Interrupt mask (`[7]` err, `[6]` idle/timeout, `[5:0]` FIFO watermarks) |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` raw IRQs, `[7:0]` masked IRQs |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | TX FIFO push (I2C master accepts `{cmd[12:8], data[7:0]}` or `0x2000` bus-clear) |
| `0x24` | `RX_DATA` | RO | RX FIFO pop |
| `0x28` | `ERR_CNT` | RO | Saturating 16-bit error counters |
| `0x2C` | `TIMEOUT` | RW | 32-bit timeout threshold in `clk` cycles (`0` disables monitoring) |

## Interface timing

Read the timing diagrams before connecting the ports. [All diagrams (17)](docs/TIMING_DIAGRAMS.md) · [WaveJSON](docs/timing/src/)

### [UART-01 · UART transmit / 8N1](docs/TIMING_DIAGRAMS.md#uart-01)

![UART-01 · UART transmit / 8N1](docs/timing/svg/uart-01.svg)

Each column is one bit time, not one clk. Start drives low. The eight data bits are sent least significant first. Stop and idle are both high. A TX FIFO write queues a word; it is not the start edge.

### [SPI-01 · SPI mode 0 / full duplex](docs/TIMING_DIAGRAMS.md#spi-01)

![SPI-01 · SPI mode 0 / full duplex](docs/timing/svg/spi-01.svg)

Sample on rising edges; shift on falling edges. D7 must already be valid at the first leading edge.

### [I2C-03 · Register read / repeated START](docs/TIMING_DIAGRAMS.md#i2c-03)

![I2C-03 · Register read / repeated START](docs/timing/svg/i2c-03.svg)

Queue 05A4, 0420, 05A5 and 1A00. Sr changes direction without STOP. The slave supplies D1. The master releases SDA on the ninth clock (NACK), then issues STOP. Read D1 from RX_DATA once available.

## Vivado 2022.2 Board Demo

Open [`demo/prj/serial_demo.xpr`](demo/prj/serial_demo.xpr) for the DaVinci Pro A7-A 35T (`xc7a35tfgg484-2`, 50 MHz), or rebuild from `demo/` with `vivado -mode batch -source build.tcl` and verify the local backend using `python -B demo/sim/check.py`. Nine FPGA bitstreams matched simulation across 5,828 records (including 360 UART glitch checks, 2,728 SPI checks, 171 I2C checks, and 480/504 UART CH340/on-chip rate sweeps).

See [demo/README.md](demo/README.md), [demo/STANDALONE.md](demo/STANDALONE.md), [demo/rev4/README.md](demo/rev4/README.md), [demo/measurements/groups.csv](demo/measurements/groups.csv), [demo/measurements/comparison.csv](demo/measurements/comparison.csv), and [demo/measurements/bus_comparison.csv](demo/measurements/bus_comparison.csv).

## Verification & Quick Start

- ModelSim SE-64 10.5 ([`scripts/run_sim.ps1`](scripts/run_sim.ps1)): All eight suites (`tb_uart`, `tb_spi`, `tb_i2c`, `tb_i2c_recovery`, `tb_uart_spi_limits`, `tb_bus_timing`, `tb_serial_edges`, and `serial_uvm_tb` at 100.00% APB functional coverage) pass ([`results/regression.txt`](results/regression.txt)), reaching 93.5% statement (`852/911`), 93.1% branch (`499/536`), and 100.0% recognized FSM state (`26/26`) coverage ([`results/coverage_summary.txt`](results/coverage_summary.txt)).
- Extended UVM suites: 240 UART, 2,448 SPI, and 123 I2C matrix combinations pass at 50 MHz ([`tb/uvm_matrix/README.md`](tb/uvm_matrix/README.md), [`results/bus_matrix`](results/bus_matrix)), alongside 280 SPI and 48 I2C boundary cases ([`tb/uvm_edges/bus_edges.sv`](tb/uvm_edges/bus_edges.sv)).
- Post-synthesis & formal checks: 294/294 single-bit netlist FSM state flips recovered cleanly in Icarus + UNISIM ([`scripts/check_fsm.py`](scripts/check_fsm.py), [`results/fsm_netlist.txt`](results/fsm_netlist.txt)), Yosys SAT induction passed on shared blocks ([`results/formal_summary.txt`](results/formal_summary.txt)), and 14/14 mutation checks triggered within 10 steps ([`results/mutation_summary.txt`](results/mutation_summary.txt)).

Requires ModelSim SE-64, Vivado 2022.2, Icarus Verilog, Python 3.9+ (`numpy`, `matplotlib`), and Yosys / `yowasp-yosys`:

```powershell
.\scripts\check_cleanroom.ps1   # Clean-room token scan + Markdown check + iverilog -Wall
.\scripts\run_sim.ps1           # Eight ModelSim suites and merged vcover report
.\scripts\run_synth.ps1         # Vivado Artix-7 OOC synthesis + netlist FSM check
python scripts/run_formal.py    # SAT induction on shared RTL blocks
python scripts/run_mutation.py  # Fault sensitivity on formal properties
```

## Documentation & References

- DO-254 docs: [HRD](docs/do254/HRD_REQUIREMENTS.md) · [HDD](docs/do254/HDD_ARCHITECTURE.md) · [HVP](docs/do254/HVP_VERIFICATION_PLAN.md) · [HRVM](docs/do254/HRVM_TRACEABILITY.md) · [Coding Standard](docs/do254/CODING_STANDARD.md)
- Standards: RTCA DO-254 / EUROCAE ED-80 (2000); ARM AMBA 3 APB v1.0 (IHI 0024B); NXP UM10204 Rev. 7.0 (2021); Motorola M68HC11 SPI Reference; C. E. Cummings, SNUG Boston 2008.
- License: [MIT License](LICENSE)
