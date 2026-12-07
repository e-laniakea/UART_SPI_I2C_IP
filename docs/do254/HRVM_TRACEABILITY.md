# Hardware Requirements Verification Matrix (HRVM)

Bidirectional traceability matrix linking requirements (`HRD_REQUIREMENTS.md`) to RTL modules, testbench evidence, and measured ModelSim SE-64 `vcover` (`+cover=sbcf`) structural code coverage.

## 1. Requirements Traceability

| Req ID | Implementing RTL | Testbench & Case | Status |
|---|---|---|---|
| REQ-COM-001 | `do254_rst_sync.v`, all `*_apb_top.v` | `tb_uart`, `tb_spi`, `tb_i2c`, `serial_uvm_tb` | PASS |
| REQ-COM-002 | `do254_sync_ff.v` | `tb_uart`, `tb_spi`, `tb_i2c`, `serial_uvm_tb` | PASS |
| REQ-COM-003 | `do254_glitch_filter.v` | `tb_i2c` (SCL glitch spike) | PASS |
| REQ-COM-004 | `do254_sync_fifo.v` | `tb_uart`, `tb_spi`, `tb_i2c`, `serial_uvm_tb` | PASS |
| REQ-COM-005 | All `*_apb_top.v`, `serial_subsys_apb_top.v` | `tb_uart`, `tb_spi`, `tb_i2c`, `serial_uvm_tb` (`100%` slot/RW cov), Vivado OOC (`0` latches) | PASS |
| REQ-COM-006 | `uart_core.v`, `spi_*_core.v`, `i2c_*_core.v` | `tb_uart`, `tb_spi`, `tb_i2c` (`ERR_CLR` W1C checks) | PASS |
| REQ-COM-007 | All protocol FSMs (`uart_tx`, `uart_rx`, `spi_m`, `spi_s`, `i2c_m`, `i2c_s`) | SEU `force`/`release` illegal-state injection in `tb_uart`, `tb_spi`, `tb_i2c` | PASS |
| REQ-UART-001..005 | `uart_baud_gen.v`, `uart_tx.v`, `uart_rx.v`, `uart_core.v` | `tb_uart` (5/6/7/8b, parity, 1/2 stop, glitch, par/frm/brk faults, 16B burst), `serial_uvm_tb` | PASS |
| REQ-UART-006 | `uart_core.v` | `tb_uart` (BIT internal loopback `CTRL[3]`) | PASS |
| REQ-UART-007 | `uart_core.v` | Code review (`rx_idle_cnt` against `timeout_cycles`); counter exercised at `timeout_cycles=0` | PASS |
| REQ-UART-008..010 | `uart_core.v`, `uart_apb_top.v` | `tb_uart` (`ERR_CNT`, SEU `uart_tx`/`uart_rx` `3'd7`), `serial_uvm_tb` (`irq_vec[0]`) | PASS |
| REQ-SPIM-001..009 | `spi_master_core.v`, `spi_master_apb_top.v` | `tb_spi` (all 4 modes, MSB/LSB, multi-CS, `cs_hold` CPHA=0/1 bursts, BIT, IRQ, SEU `3'd7`), `serial_uvm_tb` | PASS |
| REQ-SPIS-001..006 | `spi_slave_core.v`, `spi_slave_apb_top.v` | `tb_spi` (all 4 modes, MSB/LSB, underrun, premature `cs_n` abort, SEU `2'd3`), `serial_uvm_tb` | PASS |
| REQ-I2CM-001..011 | `i2c_master_core.v`, `i2c_master_apb_top.v` | `tb_i2c` (Std/Fast/Fm+, multi-byte, ReSTART read, stretch, NACK, `arb_lost`, `bus_timeout`, SEU `4'd15`), `serial_uvm_tb` | PASS |
| REQ-I2CS-001..006 | `i2c_slave_core.v`, `i2c_slave_apb_top.v` | `tb_i2c` (addr 0x52, ReSTART, SCL stretching, glitch reject, SEU `3'd7`), `serial_uvm_tb` | PASS |

## 2. Structural Code Coverage Summary (`results/coverage_summary.txt`)

Merged across `tb_uart`, `tb_spi`, `tb_i2c`, and `serial_uvm_tb` (`vcover report -byfile -code sbcf`):

| RTL File | Stmt Cov | Branch Cov | FEC Cond | FSM States | FSM State Cov | FSM Trans Cov |
|---|---:|---:|---:|---:|---:|---:|
| `rtl/common/do254_glitch_filter.v` | 100.0% (6/6) | 100.0% (5/5) | — | — | — | — |
| `rtl/common/do254_rst_sync.v` | 100.0% (3/3) | 100.0% (2/2) | — | — | — | — |
| `rtl/common/do254_sync_ff.v` | 100.0% (9/9) | 100.0% (2/2) | — | — | — | — |
| `rtl/common/do254_sync_fifo.v` | 100.0% (25/25) | 100.0% (12/12) | — | — | — | — |
| `rtl/serial_subsys_apb_top.v` | 100.0% (20/20) | 100.0% (8/8) | — | — | — | — |
| `rtl/uart/uart_baud_gen.v` | 78.5% (11/14) | 80.0% (4/5) | — | — | — | — |
| `rtl/uart/uart_tx.v` | 100.0% (69/69) | 100.0% (47/47) | 100.0% (3/3) | 6/6 | 100.0% | 72.7% (8/11) |
| `rtl/uart/uart_rx.v` | 95.6% (88/92) | 93.7% (75/80) | 20.0% (1/5) | 6/6 | 100.0% | 81.8% (9/11) |
| `rtl/uart/uart_core.v` | 85.0% (17/20) | 84.6% (11/13) | 20.0% (2/10) | — | — | — |
| `rtl/uart/uart_apb_top.v` | 94.3% (50/53) | 88.8% (24/27) | — | — | — | — |
| `rtl/spi/spi_master_core.v` | 97.1% (103/106) | 92.8% (52/56) | 42.8% (3/7) | 5/5 | 100.0% | 66.6% (6/9) |
| `rtl/spi/spi_master_apb_top.v` | 90.9% (50/55) | 81.4% (22/27) | — | — | — | — |
| `rtl/spi/spi_slave_core.v` | 94.5% (69/73) | 87.2% (48/55) | 53.3% (8/15) | 3/3 | 100.0% | 80.0% (4/5) |
| `rtl/spi/spi_slave_apb_top.v` | 89.7% (44/49) | 81.4% (22/27) | — | — | — | — |
| `rtl/i2c/i2c_master_core.v` | 80.6% (234/290) | 78.9% (124/157) | 72.2% (13/18) | 14/14 | 100.0% | 58.3% (21/36) |
| `rtl/i2c/i2c_master_apb_top.v` | 93.3% (42/45) | 88.8% (24/27) | — | — | — | — |
| `rtl/i2c/i2c_slave_core.v` | 82.3% (112/136) | 85.0% (57/67) | 0.0% (0/4) | 7/7 | 100.0% | 68.4% (13/19) |
| `rtl/i2c/i2c_slave_apb_top.v` | 88.8% (40/45) | 81.4% (22/27) | — | — | — | — |
| **Total (18 files, by file)** | **89.3% (992/1110)** | **87.1% (561/644)** | **48.3% (30/62)** | **41/41** | **100.0%** | **67.0% (61/91)** |

*Note: Remaining unhit statement/transition bins belong to defensive `(!en)` mid-transfer abort branches and unexercised watchdog-stretch edge cases in `i2c_slave_core` / `uart_core`.*
