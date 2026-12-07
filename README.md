# UART_SPI_I2C_IP

**I²C fault recovery:** Configure a nonzero watchdog if a stuck line must time out. STOP completion requires an observed filtered STOP edge, then a bus-free delay. After a timeout or FSM fault *while this master owned the bus*, disable the master and flush stale commands; verify externally that no peer owns the bus and both lines are released. Then write `ERR_CLR` bit 2 or 7 and re-enable. This clears stale local ownership, not a physical stuck line. A peer START is never cleared merely because both wires read high; arbitration loss must wait for peer STOP.

**Interface details:** SPI slave TX words are consumed on the first sampled bit, not by a speculative preload between words. UART RX captures width/parity at the start edge; change the shared baud divisor only while TX and RX are idle. I²C initial START waits for a peer STOP if a START was observed; an owned repeated START does not. Initialize the bus idle after reset. An I²C master STOP has separate release and completion intervals for every 16-bit prescale. Master error/W1C bits are `0=NACK, 1=arbitration lost, 2=timeout, 4=TX overflow, 5=RX overflow, 6=RX underflow, 7=FSM` (bit 3 reserved).

[English](README.md) | [中文文档](README_CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#directory-structure)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#verification--coverage)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20162--269%20MHz-EA580C.svg)](#artix-7-ooc-synthesis)

DO-254-oriented, vendor-neutral **UART, SPI Master/Slave, and I2C Master/Slave** IP library in pure Verilog-2001, unified behind an AMBA APB3 bus and accompanied by fault-injection unit tests, UVM 1.2 subsystem verification, structural code coverage, and Artix-7 synthesis metrics.

## IP Core Portfolio

| Core | Interface | Key Capabilities | Artix-7 LUTs / FFs | Est. Fmax | Stmt / Branch / FSM State Cov |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16x 3-sample majority RX, 5–8b, parity/stop, BIT loopback, error counters, timeout | 391 / 280 | 215.84 MHz | 94.9% / 93.6% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI M | 4 `(CPOL,CPHA)` modes, 8/16/32b, MSB/LSB, 1–8 CS, `cs_hold` burst, BIT loopback | 265 / 201 | 204.62 MHz | 95.1% / 89.2% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI S | 100% `clk`-sync (`ASYNC_REG`), 4 modes, tri-state MISO, TX underrun & CS abort detect | 245 / 179 | 269.18 MHz | 92.9% / 89.2% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + Open-Drain | Std/Fast/Fm+, command FIFO, ReSTART, stretch wait, `arb_lost`, `bus_timeout` | 443 / 264 | 162.18 MHz | 85.2% / 86.9% / 100.0% |
| **`i2c_slave_apb_top`** | APB3 + Open-Drain | 7-bit addr, 3-cycle deglitch, START/ReSTART/STOP, SCL clock stretching, timeout | 338 / 205 | 205.38 MHz | 84.7% / 85.4% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b addr) | Decodes all 5 cores (`0x000..0x4FF`) + `pslverr` + `irq_vec[4:0]` | 1724 / 1129 | 162.18 MHz | 90.8% / 89.5% / 100.0% (overall) |

All 6 tops synthesize with `0` Block RAMs and `0` inferred latches on Artix-7 (`xc7a35tcpg236-1`).

## Architecture & DO-254 Design Rules

1. **Single Clock Domain**: No derived or gated clocks; SPI Slave and I2C Slave run 100% on `clk`, and UART baud runs via single-cycle `tick_16x` enable.
2. **Boundary Hardening**: Every `*_apb_top` uses async-assert / sync-deassert `do254_rst_sync` with `rst_busy` write gating; all external pins pass `do254_sync_ff` (`ASYNC_REG = TRUE`, `SHREG_EXTRACT = NO`).
3. **Glitch Immunity**: 3-stage consensus filter (`do254_glitch_filter`) on I2C `scl_i`/`sda_i` and 3-sample majority vote on UART `rxd`.
4. **Safe Fault-Recoverable FSMs**: Unused state encodings reserved on all protocol FSMs; `default` transitions reset outputs, recover to `ST_IDLE`, and latch sticky `fsm_err` (`STATUS[23]`).
5. **Split Open-Drain & BIT**: Zero internal `inout` ports (`*_i`, `*_o`, `*_oe_n`); internal TX→RX / MOSI→MISO BIT loopback on `CTRL[3]`.

Detailed architecture, legacy-defect remediation, CSR bitfields, and DO-254 lifecycle artifacts reside in [`docs/do254/`](docs/do254/HRD_REQUIREMENTS.md).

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

## APB3 Subsystem Address Map & Common CSRs

In `serial_subsys_apb_top` (`paddr[11:0]`): `0x000` UART, `0x100` SPI Master, `0x200` SPI Slave, `0x300` I2C Master, `0x400` I2C Slave (`0x500..0xFFF` return `pslverr = 1`).

| Offset | Register | Access | Summary |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | Core ID (`0x55410100`, `0x53500100`, `0x53530100`, `0x49320100`, `0x49530100`) |
| `0x04` | `CTRL` | RW | `[0]` en, `[1]` tx_flush, `[2]` rx_flush, `[3]` loopback, `[4]` err_cnt_clr, `[5]` mode option |
| `0x08` | `CFG` | RW | Baud/prescale divider + format/polarity/address bits |
| `0x0C` | `STATUS` | RO | `[1:0]` busy flags, `[9:2]` FIFO watermarks, `[23:16]` sticky errors (`[23]` = `fsm_err`) |
| `0x10` | `ERR_CLR` | W1C | Clear sticky error flags in `STATUS[23:16]` |
| `0x14` | `IRQ_EN` | RW | Interrupt enable mask (`[7]` err, `[6]` idle/to, `[5:0]` FIFO watermarks) |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` raw IRQs, `[7:0]` masked IRQs |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | TX FIFO push (or I2C `{cmd[12:8], data[7:0]}` word) |
| `0x24` | `RX_DATA` | RO | RX FIFO pop |
| `0x28` | `ERR_CNT` | RO | Saturating 16-bit error counters |
| `0x2C` | `TIMEOUT` | RW | 32-bit hardware timeout threshold in `clk` cycles |

## Verification & Coverage

Executed in ModelSim SE-64 10.5 (`.\scripts\run_sim.ps1`):
- **`tb_uart` (PASS)**: `5–8b` frames, even/odd parity, `1/2` stop bits, BIT loopback, `16B` FIFO burst, short start-glitch rejection, injected parity/framing/break faults, SEU `uart_tx`/`uart_rx` illegal `3'd7` state recovery.
- **`tb_spi` (PASS)**: Back-to-back Master↔Slave across all 4 `(CPOL, CPHA)` modes, MSB/LSB, multi-CS, `cs_hold` bursts (`CPHA=0/1`), BIT loopback, slave underrun, premature `cs_n` abort, SEU Master `3'd7` & Slave `2'd3` state recovery.
- **`tb_i2c` (PASS)**: Open-drain pull-up bus at Std/Fast/Fm+, multi-byte write/read, Repeated-START register read, slave SCL stretching, 1-cycle glitch rejection, NACK handling, multi-master `arb_lost`, stuck-SCL `bus_timeout` recovery, SEU Master `4'd15` & Slave `3'd7` state recovery.
- **`serial_uvm_tb` (PASS)**: UVM 1.2 APB agent + scoreboard verified `24` concurrent multi-peripheral payload/ID/error transactions with `100.00%` APB functional coverage.
- **Merged `vcover` Code Coverage ([results/coverage_summary.txt](results/coverage_summary.txt))**: **90.8%** Statements (`1029/1133`), **89.5%** Branches (`577/644`), **100.0%** FSM States (`42/42`), **71.7%** FSM Transitions (`66/92`).

## Artix-7 OOC Synthesis

Synthesized Out-of-Context in Vivado 2022.2 targeting `xc7a35tcpg236-1` at `100 MHz` (`10.0 ns`). Full CSV: [results/hardware_metrics.csv](results/hardware_metrics.csv).

![Artix-7 OOC resource and Fmax summary](docs/images/artix7_resources_fmax.png)

## DO-254 Artifact Kit

- [Hardware Requirements Document (HRD)](docs/do254/HRD_REQUIREMENTS.md)
- [Hardware Design Description (HDD EN)](docs/do254/HDD_ARCHITECTURE.md) | [中文架构 (HDD CN)](docs/do254/HDD_ARCHITECTURE_CN.md)
- [Hardware Verification Plan (HVP)](docs/do254/HVP_VERIFICATION_PLAN.md)
- [Hardware Requirements Verification Matrix (HRVM)](docs/do254/HRVM_TRACEABILITY.md)
- [DO-254 RTL Coding Standard](docs/do254/CODING_STANDARD.md)

## Quick Start

Requires ModelSim SE-64, Vivado 2022.2, Icarus Verilog, and Python 3 (`numpy`, `matplotlib`):

```powershell
.\scripts\check_cleanroom.ps1   # Forbidden-string scrub + Markdown check + iverilog -Wall
.\scripts\run_sim.ps1           # Compile lint, run tb_uart/tb_spi/tb_i2c/UVM 1.2 + vcover
.\scripts\run_synth.ps1         # Run Vivado Artix-7 OOC synthesis + update PNG/CSV
```

## References

1. RTCA DO-254 / EUROCAE ED-80, *Design Assurance Guidance for Airborne Electronic Hardware*, 2000.
2. ARM Ltd., *AMBA 3 APB Protocol Specification v1.0 (IHI 0024B)*.
3. NXP Semiconductors, *UM10204: I2C-bus Specification and User Manual*, Rev. 7.0, 2021.
4. Motorola, *M68HC11 Reference Manual (SPI Section 8)*.
5. C. E. Cummings, *"Clock Domain Crossing (CDC) Design & Verification Techniques Using SystemVerilog"*, SNUG Boston, 2008.

## License

[MIT License](LICENSE)
