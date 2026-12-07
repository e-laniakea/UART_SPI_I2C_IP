# Hardware Design Description (HDD) — Architecture & CSR Map

## 1. Three-Layer IP Architecture

```text
  +-------------------------------------------------------------------+
  |  Layer 3: Bus & Safety Boundary (uart / spi_* / i2c_* _apb_top)   |
  |   - do254_rst_sync (async-assert / sync-deassert + rst_busy)      |
  |   - Uniform AMBA APB3 CSR decoder (0x00..0x2C, pslverr, IRQ mux)  |
  +-------------------------------------------------------------------+
                                    |
                                    v
  +-------------------------------------------------------------------+
  |  Layer 2: Protocol Core (uart_core / spi_*_core / i2c_*_core)     |
  |   - TX & RX do254_sync_fifo (synchronous LUT-RAM FWFT)            |
  |   - Safe fault-recoverable FSMs (default -> IDLE + fsm_err)       |
  |   - Watchdog timeout, error counters, internal BIT loopback       |
  +-------------------------------------------------------------------+
                                    |
                                    v
  +-------------------------------------------------------------------+
  |  Layer 1: Physical I/O & Noise Hardening                          |
  |   - do254_sync_ff (ASYNC_REG=TRUE) on all async pins              |
  |   - do254_glitch_filter (3-cycle consensus on I2C SCL/SDA)        |
  |   - Split open-drain signals for I2C; registered clocks/CS/TX     |
  +-------------------------------------------------------------------+
```

## 2. Legacy Defect Remediation Summary

This IP suite was written clean-room to replace ad-hoc serial RTL patterns with deterministic DO-254-aligned blocks:

| Area | Legacy Defect | Clean-Room Solution in `UART_SPI_I2C_IP` |
|---|---|---|
| Asynchronous resets & CDC | Direct asynchronous external inputs sampled in FSMs; missing reset release synchronization | `do254_rst_sync` on reset + `do254_sync_ff` (`ASYNC_REG`) on all external inputs |
| SPI Slave / Baud timing | Derived clocks (`always @(posedge sclk)`) and hardcoded magic constants | 100% single-clock (`clk`) edge-synchronized SPI slave and `tick_16x` UART tick enable |
| State machine safety | Unprotected binary/one-hot FSMs without unused-state recovery | `fsm_safe_state = "default_state"`, reserved unused states, sticky `fsm_err` fault reporting |
| I2C bus reliability | Monolithic blocking `inout` FSM with no stretch watchdog or arbitration detection | Split open-drain I/O, consensus glitch filter, clock stretching, `arb_lost`, `bus_timeout` recovery |
| SoC integration | Incompatible custom ad-hoc trigger ports across UART, SPI, and I2C | Unified AMBA APB3 register map, FIFO buffering, BIT loopback, and multi-core `serial_subsys_apb_top` |

## 3. Common AMBA APB3 CSR Register Map

Base offsets (`paddr[7:0]`) are identical across all five peripheral tops (`0x000`=UART, `0x100`=SPI_M, `0x200`=SPI_S, `0x300`=I2C_M, `0x400`=I2C_S in `serial_subsys_apb_top`):

| Offset | Name | Access | Field Summary |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | `UART=0x55410100`, `SPIM=0x53500100`, `SPIS=0x53530100`, `I2CM=0x49320100`, `I2CS=0x49530100` |
| `0x04` | `CTRL` | RW | `[0]`: enable; `[1]`: tx_fifo_flush; `[2]`: rx_fifo_flush; `[3]`: BIT loopback (UART/SPIM); `[4]`: err_cnt_clr; `[5]`: cs_hold (SPIM) / stop_on_nack (I2CM) / stretch_en (I2CS) |
| `0x08` | `CFG` | RW | Core timing/format config (see per-core breakdown below) |
| `0x0C` | `STATUS` | RO | `[0]`: busy; `[1]`: rx_busy (UART) / bus_active (I2CM); `[9:2]`: TX/RX FIFO empty/full/almost flags; `[23:16]`: sticky `err_status` (`[23]`=`fsm_err`) |
| `0x10` | `ERR_CLR` | W1C | Write 1 to clear corresponding bit in `STATUS[23:16]` |
| `0x14` | `IRQ_EN` | RW | `[7:0]` Interrupt enable mask (`[7]` error, `[6]` idle/timeout, `[5]` tx_aempty, `[4]` rx_afull, `[3]` rx_full, `[2]` rx_avail, `[1]` tx_ready, `[0]` tx_empty) |
| `0x18` | `IRQ_STAT` | RO | `[15:8]`: `irq_raw`; `[7:0]`: `irq_raw & irq_en` |
| `0x1C` | `FIFO_LVL` | RO | `[31:16]`: `tx_count`; `[15:0]`: `rx_count` |
| `0x20` | `TX_DATA` | WO | Push TX byte/word or I2C command word (`{cmd[7:0], data[7:0]}`) |
| `0x24` | `RX_DATA` | RO | Pop RX byte/word (`0` when empty; sets `rx_udf` if empty) |
| `0x28` | `ERR_CNT` | RO | Packed 16-bit saturating hardware error counters |
| `0x2C` | `TIMEOUT` | RW | 32-bit hardware watchdog/timeout threshold in `clk` cycles (`0` = disabled) |

### Core-Specific `CFG` (`0x08`) & `TX_DATA` (`0x20`) Bitfields
- **UART `CFG`**: `[15:0]=baud_div` (`baud = f_clk / (16*(baud_div+1))`), `[17:16]=data_bits` (`00=5..11=8`), `[18]=parity_en`, `[19]=parity_odd`, `[20]=stop_bits` (`0=1, 1=2`).
- **SPI Master `CFG`**: `[15:0]=sclk_div`, `[16]=cpol`, `[17]=cpha`, `[18]=lsb_first`, `[21:19]=cs_sel[2:0]`.
- **SPI Slave `CFG`**: `[15:0]=idle_fill` (low 8 bits for 8-bit, full 16 bits for 16-bit, replicated `{idle_fill, idle_fill}` for 32-bit), `[16]=cpol`, `[17]=cpha`, `[18]=lsb_first`.
- **I2C Master `CFG`**: `[15:0]=prescale` (quarter-SCL clocks, clamped `>= 8`).
- **I2C Master `TX_DATA`**: `[7:0]=data`, `[8]=START/ReSTART`, `[9]=READ`, `[10]=WRITE`, `[11]=STOP`, `[12]=NACK_ON_READ`.
- **I2C Slave `CFG`**: `[6:0]=own_addr`.
