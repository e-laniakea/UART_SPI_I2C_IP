# UART_SPI_I2C_IP

[English](README.md) | [中文文档](README_CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#directory-structure)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#verification--coverage)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20162--269%20MHz-EA580C.svg)](#artix-7-ooc-synthesis)

Synthesizable Verilog-2001 **UART, SPI Master/Slave, and I2C Master/Slave** IP cores behind a unified AMBA APB3 register interface, verified with fault-injection unit tests, UVM 1.2 subsystem regression, code coverage, and Artix-7 OOC synthesis.

## IP Core Summary

| Core | Interface | Capabilities | Artix-7 LUTs / FFs | Est. Fmax | Stmt / Branch / FSM State Cov |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16x 3-sample RX, 5-8b, parity/stop, BIT loopback, error counters, timeout | 414 / 280 | 247.40 MHz | 94.8% / 93.6% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI M | 4 `(CPOL,CPHA)` modes, 8/16/32b, MSB/LSB, 1-8 CS, `cs_hold`, BIT loopback | 290 / 217 | 210.39 MHz | 95.2% / 89.2% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI S | Full `clk`-sync, 4 modes, tri-state MISO, TX underrun & CS abort detect | 245 / 179 | 269.18 MHz | 92.9% / 89.2% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + Open-Drain | Std/Fast/Fm+, cmd FIFO, ReSTART, stretch wait, `arb_lost`, `bus_timeout` | 582 / 274 | 161.52 MHz | 88.1% / 87.8% / 100.0% |
| **`i2c_slave_apb_top`** | APB3 + Open-Drain | 7-bit addr, 3-cycle filter, START/ReSTART/STOP, SCL stretch, timeout | 338 / 205 | 205.38 MHz | 84.7% / 85.4% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b addr) | Integrates all 5 cores (`0x000..0x4FF`) + `pslverr` + `irq_vec[4:0]` | 1881 / 1155 | 161.52 MHz | 91.2% / 89.8% / 100.0% (overall) |

All 6 tops synthesize with `0` Block RAMs and `0` inferred latches on Artix-7 (`xc7a35tcpg236-1`).

## Features

- **Single Clock Domain**: All cores run synchronously on `clk`; UART baud timing uses a 1-cycle `tick_16x` enable
- **Reset & Input Sync**: Async-assert/sync-deassert `do254_rst_sync` with `rst_busy` bus gating plus `do254_sync_ff` (`ASYNC_REG`) on external pins
- **Digital Filtering**: 3-stage consensus filter on I2C `scl_i`/`sda_i` and 16x 3-sample majority vote on UART `rxd`
- **Safe Fault-Recoverable FSMs**: Unused encodings reserved; `default` branches clear outputs to `ST_IDLE` and set `fsm_err` (`STATUS[23]`)
- **Split Open-Drain & BIT**: Uses `*_i` / `*_o` / `*_oe_n` instead of internal `inout`, with internal loopback on UART and SPI Master (`CTRL[3]`)

Layered diagrams and CSR bitfields are in [`docs/do254/HDD_ARCHITECTURE.md`](docs/do254/HDD_ARCHITECTURE.md).

## APB3 Register Map

In `serial_subsys_apb_top` (`paddr[11:0]`): `0x000` UART, `0x100` SPI Master, `0x200` SPI Slave, `0x300` I2C Master, `0x400` I2C Slave (`0x500..0xFFF` return `pslverr = 1`).

| Offset | Register | Access | Summary |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | Core ID (`0x55410100`, `0x53500100`, `0x53530100`, `0x49320100`, `0x49530100`) |
| `0x04` | `CTRL` | RW | `[0]` en, `[1]` tx_flush, `[2]` rx_flush, `[3]` loopback, `[4]` err_cnt_clr, `[5]` mode option |
| `0x08` | `CFG` | RW | Baud/prescale divider and frame, polarity, or slave address bits |
| `0x0C` | `STATUS` | RO | `[1:0]` busy flags, `[9:2]` FIFO watermarks, `[23:16]` sticky errors (`[23]` = `fsm_err`) |
| `0x10` | `ERR_CLR` | W1C | Write 1 to clear sticky error flags in `STATUS[23:16]` (`[3]` reserved on I2C Master) |
| `0x14` | `IRQ_EN` | RW | Interrupt enable mask (`[7]` err, `[6]` idle/to, `[5:0]` FIFO watermarks) |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` raw IRQs, `[7:0]` masked IRQs |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | TX FIFO push (I2C Master `{cmd[12:8], data[7:0]}`) |
| `0x24` | `RX_DATA` | RO | RX FIFO pop |
| `0x28` | `ERR_CNT` | RO | Saturating 16-bit error counters |
| `0x2C` | `TIMEOUT` | RW | 32-bit hardware timeout threshold in `clk` cycles |

## Directory Structure

```text
UART_SPI_I2C_IP/
├── rtl/
│   ├── common/                  # do254_sync_ff, do254_rst_sync, do254_glitch_filter, do254_sync_fifo
│   ├── uart/                    # uart_baud_gen, uart_tx, uart_rx, uart_core, uart_apb_top
│   ├── spi/                     # spi_master_{core,apb_top}, spi_slave_{core,apb_top}
│   ├── i2c/                     # i2c_master_{core,apb_top}, i2c_slave_{core,apb_top}
│   └── serial_subsys_apb_top.v  # 5-core integrated APB3 subsystem
├── constraints/                 # serial_ip_timing.xdc
├── tb/
│   ├── common/apb_bfm.sv        # APB3 master tasks + protocol assertions
│   ├── unit/                    # tb_uart, tb_spi, tb_i2c (directed + fault injection + SEU)
│   └── uvm/                     # UVM 1.2 env, scoreboard, coverage & serial_subsys_test
├── bench/                       # Vivado OOC synth script + report parser/plotter
├── scripts/                     # run_sim.ps1, run_synth.ps1, check_cleanroom.ps1
├── results/                     # coverage_summary.txt, hardware_metrics.csv
└── docs/
    ├── do254/                   # HRD, HDD (EN/CN), HVP, HRVM, CODING_STANDARD
    └── images/                  # artix7_resources_fmax.png
```

## Verification & Coverage

Executed in ModelSim SE-64 10.5 (`.\scripts\run_sim.ps1`):
- **`tb_uart` (PASS)**: `5-8b` frames, parity, `1/2` stop bits, BIT loopback, `16B` burst, `+/-2.08%` back-to-back RX burst, exact TX period, glitch rejection, parity/frame/break faults, and SEU `3'd7` recovery.
- **`tb_spi` (PASS)**: All 4 `(CPOL, CPHA)` modes, MSB/LSB, multi-CS, `cs_hold` bursts, `sclk_div=1` BIT check, underrun, premature `cs_n` abort, and SEU recovery.
- **`tb_i2c` (PASS)**: Std/Fast/Fm+, multi-byte R/W, ReSTART read, SCL stretching, 16-bit prescale STOP, NACK/`arb_lost` queue purge, `bus_timeout` recovery, and SEU recovery.
- **`serial_uvm_tb` (PASS)**: UVM 1.2 APB agent + scoreboard verified `24` concurrent multi-peripheral transactions with `100.00%` APB coverage.
- **Merged `vcover` Code Coverage ([results/coverage_summary.txt](results/coverage_summary.txt))**: **91.2%** Statements (`1061/1163`), **89.8%** Branches (`585/651`), **100.0%** FSM States (`42/42`), **73.6%** FSM Transitions (`67/91`).

## Artix-7 OOC Synthesis

Synthesized Out-of-Context in Vivado 2022.2 targeting `xc7a35tcpg236-1` at `100 MHz` (`10.0 ns`). Raw CSV: [results/hardware_metrics.csv](results/hardware_metrics.csv).

![Artix-7 OOC resource and Fmax summary](docs/images/artix7_resources_fmax.png)

## Quick Start

Requires ModelSim SE-64, Vivado 2022.2, Icarus Verilog, and Python 3 (`numpy`, `matplotlib`):

```powershell
.\scripts\check_cleanroom.ps1   # Clean-room token scan + Markdown check + iverilog -Wall
.\scripts\run_sim.ps1           # Lint + tb_uart/tb_spi/tb_i2c/UVM 1.2 + vcover report
.\scripts\run_synth.ps1         # Vivado Artix-7 OOC synthesis + update PNG/CSV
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
