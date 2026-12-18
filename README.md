# UART_SPI_I2C_IP

Lean, high-Fmax, SEU-hardened, strict **IEEE 1364-2001 (Verilog-2001)** APB3 Serial Peripheral Subsystem (`UART`, `SPI Master`, `SPI Slave`, `I2C Master`, `I2C Slave`, unified in `serial_subsys_apb`), verified with a layered **UVM 1.2** testbench (**100.0% Statement / 100.0% Branch / 100.0% FEC Condition / 100.0% FSM States / 100.0% Functional Coverage / 100.0% Assertions** across 50 / 100 / 200 MHz, 8/32-bit SPI, and 306-vector SEU injection) and signed off on **Xilinx Artix-7 (`xc7a35tcpg236-1`)** in **Vivado 2022.2** (7 OOC + Virtual-IO builds + **306/306 UNISIM gate-level netlist SEU verification**).

---

## 1. Architecture & Directory Layout

Every RTL module follows a strict **one-module-per-file** rule in pure Verilog-2001 (zero `$clog2`, zero `$fatal`, zero SystemVerilog constructs; **0 errors, 0 warnings** under both `iverilog -g2001 -Wall` and ModelSim `vlog -vlog01compat -lint` in both default and `SERIAL_SAFE_FSM` modes):

```text
UART_SPI_I2C_IP/
├── rtl/
│   ├── common/
│   │   ├── synth_attrs.vh        # Portable ASYNC_REG / RAM / `SERIAL_SAFE_FSM attributes
│   │   ├── rst_sync.v            # Async-assert, sync-deassert reset synchronizer
│   │   ├── sync_1bit.v           # Strictly 1-bit CDC input synchronizer
│   │   ├── glitch_filter.v       # Exact STAGES-cycle consensus filter
│   │   ├── sync_fifo.v           # Registered-output FWFT FIFO (breaks RAMD32->LUT path)
│   │   └── apb_reg_if.v          # Zero-wait registered APB3 CSR bank (0x00..0x2C, 9-bit W1C EVT/IRQ)
│   ├── uart/                     # uart_baud_gen (8-bit frac), uart_tx, uart_rx, uart_core, uart_apb
│   ├── spi/                      # spi_master_core/apb, spi_slave_core/apb
│   ├── i2c/                      # i2c_master_core/apb, i2c_slave_core/apb
│   └── serial_subsys_apb.v       # 5-slot APB3 subsystem top (single shared rst_sync)
├── constraints/
│   └── serial_ip_scoped.xdc      # Portable cell-first XDC (0 XDCB-5, 0 TIMING-11, 0 Meth violations)
├── tb/                           # Layered UVM 1.2 TB (interfaces, seu_if, RAL, 4 VIP agents, env, 8 tests)
├── scripts/
│   ├── run_uvm.ps1               # Dual-mode Verilog-2001 lint + 13-config UVM 1.2 regression + coverage
│   ├── synth_ooc.tcl             # Vivado 2022.2 Artix-7 7-build OOC + Virtual-IO + funcsim netlist export
│   ├── check_fsm_seu.py          # Static netlist audit + 306-vector Vivado UNISIM gate-level SEU campaign
│   └── run_synth.ps1             # End-to-end Vivado synthesis + UNISIM gate-level SEU launcher
└── results/
    ├── uvm_coverage_totals.txt   # Merged RTL code + functional + assertion coverage totals (100% SBC/FSM/CVG/SVA)
    ├── uvm_coverage_summary.txt  # Per-file RTL code coverage breakdown
    ├── uvm_func_coverage.txt     # Merged UVM covergroup report (112/112 bins = 100.0%)
    ├── hardware_metrics.csv      # Vivado Artix-7 7-build utilization, OOC & IO timing, methodology CSV
    └── seu_netlist_report.txt    # 306/306 Vivado UNISIM gate-level SEU verification report
```

### Key Architectural Highlights

| Area | Design & Verification Features |
|------|-------------------------------|
| **SEU Hardening (`SERIAL_SAFE_FSM`)** | All 6 FSMs (`uart_tx`, `uart_rx`, `spi_master_core`, `spi_slave_core`, `i2c_master_core`, `i2c_slave_core`) use distance-2 one-hot encoding. Default build lets Vivado optimize freely with `fsm_safe_state = "default_state"`. Defining `` `SERIAL_SAFE_FSM `` locks `(* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)`, guaranteeing 1-cycle recovery to `ST_IDLE`, safe bus release, and `EVT_STAT[8]` (`FSM_ERR`) W1C + `IRQ_EN[8]` reporting even when `en == 0`. |
| **FIFO & APB3** | Registered-output FWFT `sync_fifo` breaks `RAMD32 -> LUT` critical paths; `apb_reg_if` captures reads in `SETUP` phase for 0-wait registered `prdata`/`pslverr`; atomic same-cycle W1C `EVT_STAT[8:0]` & WO `CTRL` pulses; edge-triggered W1C `xfer_done` eliminates un-clearable `~busy` level IRQs. |
| **UART** | Preloaded 17-bit down-counter with **8-bit Bresenham fractional divider (`baud_frac[7:0]`, 1/256 step)** and immediate dynamic-change reload; dead-code-free early false-start glitch rejection; `!rx_busy`-gated 32-bit RX idle timeout. |
| **SPI Master / Slave** | True `cs_hold` across empty TX FIFO; zero-gap bursts; dynamic target/CPOL switch safety; parameterized `SETUP_MIN = 2*SYNC_STAGES+1`; falling-edge-only `spi_slave` entry; full 32-bit `idle_fill` in `CFG2`; verified at both 8-bit and 32-bit word widths. |
| **I2C Master / Slave** | Frequency-independent asymmetric `{high_half, low_half}` 16-bit timing (zero 50 MHz hardcoding, meets NXP UM10204 at 50/100/200 MHz); full multi-master clock sync (`peer_fall`) & arbitration (TX bit, `qphase=2` late pull-down on TX & Read-ACK, bounded `ST_STOP_WAIT` zero deadlock); `scl_prev`-qualified `start_det`/`stop_det`; post-reset `mon_armed` settle window; dedicated `CTRL[5]` 9-pulse `bus_clear`; `i2c_slave` with programmable 8-bit `tsu_dat_cycles` and global active-state 32-bit watchdog. |
| **Subsystem & XDC** | Single shared `rst_sync` with uniform `pready` reset blocking across mapped and unmapped slots and registered `slot_q`/`pslverr` decode; portable cell-first `serial_ip_scoped.xdc` achieving **0 `XDCB-5`**, **0 `TIMING-11`**, **0 methodology violations**. |

---

## 2. Memory Map & Register Map

### Subsystem Slot Map (`serial_subsys_apb`, `paddr[11:0]`)

| Slot | Base Address | Peripheral | `IP_ID` (`0x00`) |
|------|--------------|------------|------------------|
| 0 | `0x000` | `uart_apb` | `0x5541_0200` |
| 1 | `0x100` | `spi_master_apb` | `0x5350_0200` |
| 2 | `0x200` | `spi_slave_apb` | `0x5353_0200` |
| 3 | `0x300` | `i2c_master_apb` | `0x4932_0200` |
| 4 | `0x400` | `i2c_slave_apb` | `0x4953_0200` |

Unmapped slots (`paddr[11:8] >= 5`) return `prdata = 32'h0` and `pslverr = 1'b1`.

### Uniform Per-Peripheral Register Map (`0x00` .. `0x2C`)

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `0x00` | `IP_ID` | RO | Peripheral signature |
| `0x04` | `CTRL` | RW / WO | `[0]` `en`; `[1]` `tx_flush` (WO); `[2]` `rx_flush` (WO); `[3]` `loopback` (UART/SPIM); `[4]` `cs_hold` (SPIM) / `stop_on_nack` (I2CM) / `stretch_en` (I2CS); `[5]` `bus_clear` (I2CM WO) |
| `0x08` | `CFG` | RW | UART: `{baud_frac[7:0], 3'd0, stop2, parity_odd, parity_en, data_bits[1:0], baud_div[15:0]}`<br>SPIM: `{10'd0, cs_sel[2:0], lsb, cpha, cpol, sclk_div[15:0]}`<br>SPIS: `{29'd0, lsb, cpha, cpol}`<br>I2CM: `{high_half[15:0], low_half[15:0]}`<br>I2CS: `{16'd0, tsu_dat[7:0], 1'b0, own_addr[6:0]}` |
| `0x0C` | `STATUS` | RO | `[0]` `busy` (`tx_busy` on UART); `[1]` `bus_busy` (I2CM) / `rx_busy` (UART); `[5:2]` `{rx_full, rx_empty, tx_full, tx_empty}`; `[9:6]` `{rx_afull, rx_aempty, tx_afull, tx_aempty}` |
| `0x10` | `EVT_STAT` | RW1C | `[0]` `xfer_done` (UART: `rx_idle_to`); `[1]` `tx_ovf`; `[2]` `rx_ovf`; `[3]` `rx_udf`; `[7:4]` protocol sticky events; **`[8]` `fsm_err` (SEU illegal state)** |
| `0x14` | `IRQ_EN` | RW | `[0]` `tx_empty`; `[1]` `tx_aempty`; `[2]` `rx_nempty`; `[3]` `rx_afull`; `[4]` `rx_full`; `[5]` `xfer_done/rx_to`; `[6]` `fifo_err`; `[7]` `proto_err`; **`[8]` `fsm_err`** |
| `0x18` | `IRQ_STAT` | RO | `{7'd0, irq_raw[8:0], 7'd0, irq_masked[8:0]}` (`irq = |irq_masked`) |
| `0x1C` | `FIFO_LVL` | RO | `[31:16]` `tx_count`, `[15:0]` `rx_count` |
| `0x20` | `TX_DATA` | WO | Push TX word (I2CM cmd: `[12] nack_rd, [11] stop, [10] wr, [9] rd, [8] start, [7:0] data`) |
| `0x24` | `RX_DATA` | RO | Atomic pop RX word (empty read returns `0` and latches `rx_udf`) |
| `0x28` | `TIMEOUT` | RW | 32-bit cycle watchdog (`0` = disabled) |
| `0x2C` | `CFG2` | RW | SPIS: full 32-bit `idle_fill` word transmitted on TX underrun |

### Frequency-Independent I2C Master Timing Formula (`CFG`)

For any system clock frequency `F_clk` (verified live at **50 MHz, 100 MHz, and 200 MHz** under NXP UM10204 assertions):

- `low_half  = round(t_LOW  * F_clk / 2)` (clamped to `>= FB_LAT + 2`)
- `high_half = round(t_HIGH * F_clk / 2)` (clamped to `>= FB_LAT + 2`)
- `t_SCL ≈ 2 * (low_half + high_half) / F_clk`

Example presets at `F_clk = 100 MHz`:
- **100 kHz Standard-mode**: `low_half = 250`, `high_half = 250` (`CFG = 32'h00FA_00FA`, reset default)
- **400 kHz Fast-mode**: `low_half = 70`, `high_half = 55` (`CFG = 32'h0037_0046`)
- **1 MHz Fast-mode Plus**: `low_half = 28`, `high_half = 22` (`CFG = 32'h0016_001C`)

---

## 3. UVM 1.2 Verification Summary (100% Code & Functional Coverage)

Run dual-mode strict Verilog-2001 lint + 13-configuration UVM 1.2 regression + coverage merge:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_uvm.ps1
```

- **Strict Verilog-2001 Lint**: `iverilog -g2001 -Wall` & ModelSim `vlog -vlog01compat -lint` (**0 errors, 0 warnings** in both default and `SERIAL_SAFE_FSM` modes).
- **UVM 1.2 Regression**: **13 / 13 configurations PASSED** (`50 MHz / 100 MHz / 200 MHz`, `8-bit & 32-bit SPI`, `0 UVM_ERROR`, `0 UVM_FATAL`, `0 APB3 SVA violations`, `0 NXP UM10204 timing violations`):
  - `tc_reg_ral`, `tc_uart_rand` (50/100/200 MHz), `tc_spi_rand` (8-bit & 32-bit), `tc_i2c_master_rand` (50/100/200 MHz), `tc_i2c_slave_rand`, `tc_fifo_irq_race`, `tc_subsys_stress`, `tc_fsm_seu` (306-vector SEU).
- **Merged Coverage (Zero Exclusions)** — see `results/uvm_coverage_totals.txt`:
  - **RTL Statements (by file)**: **100.0%** (`916 / 916`)
  - **RTL Branches (by file)**: **100.0%** (`514 / 514`)
  - **RTL FEC Condition Terms (by file)**: **100.0%** (`112 / 112`)
  - **FSM States**: **100.0%** (`42 / 42`)
  - **UVM Functional Covergroups**: **100.0%** (`112 / 112` bins across 4 covergroups)
  - **Protocol Assertions**: **100.0%** (`5 / 5`)

---

## 4. Vivado 2022.2 Artix-7 (`xc7a35tcpg236-1`) & UNISIM Gate-Level SEU Sign-Off

Run all 7 Vivado builds (OOC + 2.0 ns Virtual-IO timing & methodology + `SERIAL_SAFE_FSM` netlist export) followed by the 306-vector UNISIM gate-level SEU fault-injection campaign:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_synth.ps1
```

| Build Target | LUT | FF | LUTRAM | BRAM / DSP / Latch | OOC WNS / Fmax | IO-Constrained WNS / Fmax (2 ns I/O) | `XDCB-5` / CritWarn / Meth(IO) |
|---|---|---|---|---|---|---|---|
| `uart_apb` | 435 | 308 | 16 | 0 / 0 / 0 | `+4.369 ns` / **177.59 MHz** | `+2.658 ns` / **136.20 MHz** | **0 / 0 / 0** |
| `spi_master_apb` | 393 | 266 | 16 | 0 / 0 / 0 | `+3.956 ns` / **165.45 MHz** | `+3.051 ns` / **143.91 MHz** | **0 / 0 / 0** |
| `spi_slave_apb` | 284 | 220 | 16 | 0 / 0 / 0 | `+4.573 ns` / **184.26 MHz** | `+1.895 ns` / **123.38 MHz** | **0 / 0 / 0** |
| `i2c_master_apb` | 858 | 379 | 20 | 0 / 0 / 0 | `+2.800 ns` / **138.89 MHz** | `+2.324 ns` / **130.28 MHz** | **0 / 0 / 0** |
| `i2c_slave_apb` | 377 | 240 | 16 | 0 / 0 / 0 | `+4.595 ns` / **185.01 MHz** | `+2.693 ns` / **136.86 MHz** | **0 / 0 / 0** |
| `serial_subsys_apb` | **2376** | **1410** | 84 | 0 / 0 / 0 | `+3.255 ns` / **148.26 MHz** | `+1.556 ns` / **118.43 MHz** | **0 / 0 / 0** |
| `serial_subsys_apb_safe` (`SERIAL_SAFE_FSM=1`) | **2490** | **1421** | 84 | 0 / 0 / 0 | `+2.624 ns` / **135.57 MHz** | `+1.556 ns` / **118.43 MHz** | **0 / 0 / 0** |

- **Hold Timing**: `WHS = +0.130 ns` across all 7 builds; exact async-pin XDC matching (`rst_clr_matched = 2`, `sync_d_matched = 9` on subsystem builds).
- **UNISIM Gate-Level SEU Campaign** (`results/seu_netlist_report.txt`, zero behavioral RTL linked):
  - **Static Netlist Audit**: All 6 FSMs preserve exact `FDPE`/`FDCE` one-hot `state_reg[0..W-1]`; all 5 `apb_reg_if` instances preserve `FDCE evt_stat_reg[8]`.
  - **Phase A**: **294 / 294** exhaustive single-bit flip vectors PASSED (both `en=0` and `en=1`), verifying 1-cycle recovery to `ST_IDLE`, safe bus release, `EVT_STAT[8]` + `irq_vec` + `irq_any` + W1C clear.
  - **Phase B**: **12 / 12** live active-transfer SEU injections PASSED (0-hot & 2-hot across all 6 FSMs).
