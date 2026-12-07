# Hardware Requirements Document (HRD)

`UART_SPI_I2C_IP` — DO-254 Oriented Serial Peripheral IP Library (Target DAL-A / DAL-B)

## 1. Common Platform Requirements (`REQ-COM`)

| Req ID | Requirement Description | Verification Method |
|---|---|---|
| REQ-COM-001 | Each APB3 IP top shall use an asynchronous-assert, synchronous-deassert reset synchronizer (`do254_rst_sync`, `STAGES >= 2`) asserting `rst_busy` during reset release and gating bus writes while busy. | Simulation, Code Review |
| REQ-COM-002 | All asynchronous external serial inputs (`uart_rx`, SPI slave `cs_n`/`sclk`/`mosi`, SPI master `miso`, I2C `scl_i`/`sda_i`) shall pass through multi-stage synchronizers (`do254_sync_ff`, `STAGES >= 2`, `ASYNC_REG = TRUE`, `SHREG_EXTRACT = NO`). | Synth Netlist & Simulation |
| REQ-COM-003 | I2C physical inputs shall pass through a synchronous digital consensus glitch filter (`do254_glitch_filter`) rejecting short spikes. | Fault Injection (`tb_i2c`) |
| REQ-COM-004 | TX/RX buffering shall use synchronous single-clock FIFOs (`do254_sync_fifo`) providing full, empty, almost_full, almost_empty, live count, synchronous flush, and overflow/underflow pulses. | Unit & UVM Simulation |
| REQ-COM-005 | All peripherals shall expose a uniform AMBA APB3 slave register interface (`0x00..0x2C`, plus `0x000..0x4FF` subsystem decode), zero-wait `pready = 1`, `pslverr = 1` on unmapped offsets/slots, and zero inferred latches. | Unit, UVM & Vivado Synth |
| REQ-COM-006 | All sticky error flags shall be readable in `STATUS[23:16]` and clearable via write-1-to-clear (`ERR_CLR` `0x10`). | Fault Injection Suites |
| REQ-COM-007 | All finite state machines shall reserve unused encodings and implement a hardware `default` safe transition to `IDLE` while asserting a sticky `fsm_err` fault bit. | SEU Fault Injection |

## 2. UART IP Requirements (`REQ-UART-001..010`)

| Req ID | Requirement Description | Verification Method |
|---|---|---|
| REQ-UART-001 | `uart_baud_gen` shall derive a single-cycle `16x` oversampling tick (`tick_16x`) from a 16-bit `baud_div` without derived or gated clocks. | Unit (`tb_uart`), Lint |
| REQ-UART-002 | `uart_tx` shall support configurable 5/6/7/8 data bits, none/even/odd parity, and 1 or 2 stop bits with registered `txd` idling high. | Unit (`tb_uart`) |
| REQ-UART-003 | `uart_rx` shall perform 16x oversampling with 3-sample majority vote at mid-bit and reject false start pulses shorter than half a bit period. | Unit & Glitch Injection (`tb_uart`) |
| REQ-UART-004 | `uart_rx` shall detect parity error, framing error, and line break (`zero_acc == 0` at invalid stop) cleanly without hanging reception. | Fault Injection (`tb_uart`) |
| REQ-UART-005 | `uart_core` shall integrate 16-entry synchronous FWFT TX and RX FIFOs sustaining zero-drop 16-byte back-to-back transfers. | Unit & UVM (`serial_uvm_tb`) |
| REQ-UART-006 | `uart_core` shall provide internal Built-In Self-Test (BIT) loopback (`CTRL[3]`) muxing `txd` directly into RX. | Unit (`tb_uart`) |
| REQ-UART-007 | `uart_core` shall monitor RX FIFO idle timeout (`TIMEOUT` `0x2C`) when non-empty. | RTL & Code Review |
| REQ-UART-008 | `uart_core` shall accumulate saturating 16-bit `parity_err_cnt` and `frame_err_cnt` counters clearable via `CTRL[4]`. | Fault Injection (`tb_uart`) |
| REQ-UART-009 | All UART FSMs (`uart_tx`, `uart_rx`) shall recover cleanly to `ST_IDLE` on illegal state injection and latch sticky `fsm_err` (`STATUS[23]`). | SEU Force (`tb_uart`) |
| REQ-UART-010 | `uart_apb_top` shall generate maskable interrupts (`IRQ_EN`/`IRQ_STAT`) for TX/RX FIFO watermarks and sticky error conditions. | Unit & UVM (`serial_uvm_tb`) |

## 3. SPI Master & Slave IP Requirements (`REQ-SPIM-001..009`, `REQ-SPIS-001..006`)

| Req ID | Requirement Description | Verification Method |
|---|---|---|
| REQ-SPIM-001 | `spi_master_core` shall support all four SPI clock modes `(CPOL, CPHA) = (0,0), (0,1), (1,0), (1,1)`. | Unit (`tb_spi`) |
| REQ-SPIM-002 | `spi_master_core` shall support programmable 16-bit clock division (`sclk_div`) with glitch-free registered `spi_sclk`. | Unit (`tb_spi`) |
| REQ-SPIM-003 | `spi_master_core` shall support configurable `DATA_WIDTH` (`8`/`16`/`32`) and MSB-first / LSB-first serialization. | Unit (`tb_spi`), Lint |
| REQ-SPIM-004 | `spi_master_core` shall support `1..8` chip-select outputs (`spi_cs_n`) selectable via `CFG[21:19]`. | Unit (`tb_spi`) |
| REQ-SPIM-005 | `spi_master_core` shall support continuous multi-word burst framing with `CS_n` held active (`cs_hold`, `CTRL[5]`). | Unit (`tb_spi`), UVM |
| REQ-SPIM-006 | `spi_master_core` shall integrate TX/RX synchronous FWFT FIFOs with overflow/underflow flags and `rx_ovf_cnt`. | Unit & UVM (`serial_uvm_tb`) |
| REQ-SPIM-007 | `spi_master_core` shall provide internal BIT loopback (`CTRL[3]`) routing `spi_mosi` to RX. | Unit (`tb_spi`) |
| REQ-SPIM-008 | `spi_master_core` FSM shall recover safely to `ST_IDLE`, release `spi_cs_n` high, and latch `fsm_err` on illegal state injection. | SEU Force (`tb_spi`) |
| REQ-SPIM-009 | `spi_master_apb_top` shall provide maskable interrupts for FIFO watermarks, idle, and error events. | Unit (`tb_spi`), UVM |
| REQ-SPIS-001 | `spi_slave_core` shall operate 100% synchronously on `clk` (no derived SCLK clock domain) after 2-FF synchronization of `cs_n`, `sclk`, `mosi`. | Lint, Vivado Synth, Unit |
| REQ-SPIS-002 | `spi_slave_core` shall support all four `(CPOL, CPHA)` modes and MSB/LSB-first bit ordering. | Unit (`tb_spi`), UVM |
| REQ-SPIS-003 | `spi_slave_core` shall drive `spi_miso_o` and tri-state enable `spi_miso_oe_n` active only when enabled and `cs_n_sync == 0`. | Unit (`tb_spi`), UVM |
| REQ-SPIS-004 | `spi_slave_core` shall transmit `idle_fill` on TX FIFO empty and latch `tx_underrun` + increment `tx_udf_cnt`. | Fault Injection (`tb_spi`) |
| REQ-SPIS-005 | `spi_slave_core` shall recover cleanly and latch `abort` (`STATUS[20]`) if `cs_n` deasserts mid-word. | Fault Injection (`tb_spi`) |
| REQ-SPIS-006 | `spi_slave_core` FSM shall recover safely to `ST_IDLE` and latch `fsm_err` on illegal state injection. | SEU Force (`tb_spi`) |

## 4. I2C Master & Slave IP Requirements (`REQ-I2CM-001..011`, `REQ-I2CS-001..006`)

| Req ID | Requirement Description | Verification Method |
|---|---|---|
| REQ-I2CM-001 | `i2c_master_core` shall expose split open-drain I/O (`scl_i/o/oe_n`, `sda_i/o/oe_n`) with zero internal `inout` ports. | Unit (`tb_i2c`), Synth |
| REQ-I2CM-002 | `i2c_master_core` shall filter `scl_i`/`sda_i` via 2-FF sync + 3-stage consensus glitch filter. | Fault Injection (`tb_i2c`) |
| REQ-I2CM-003 | `i2c_master_core` shall support Standard (100 kHz), Fast (400 kHz), and Fm+ (1 MHz) speeds via `prescale`. | Unit (`tb_i2c`), UVM |
| REQ-I2CM-004 | Command-tagged TX FIFO shall execute START, WRITE, READ (ACK/NACK), and STOP primitives. | Unit (`tb_i2c`), UVM |
| REQ-I2CM-005 | `i2c_master_core` shall execute Repeated-START (ReSTART) multi-byte write-then-read sequences without releasing the bus. | Unit (`tb_i2c`), UVM |
| REQ-I2CM-006 | `i2c_master_core` shall pause SCL phase progression when slave holds SCL low (clock stretching). | Unit (`tb_i2c`) |
| REQ-I2CM-007 | `i2c_master_core` shall detect NACK on slave address/data, increment `nack_err_cnt`, and issue STOP when `stop_on_nack == 1`. | Fault Injection (`tb_i2c`) |
| REQ-I2CM-008 | `i2c_master_core` shall detect multi-master arbitration loss (`arb_lost`) and release `scl_oe_n`/`sda_oe_n`. | Fault Injection (`tb_i2c`) |
| REQ-I2CM-009 | `i2c_master_core` shall abort and release bus lines when SCL remains low longer than `timeout_cycles`, latching `bus_timeout`. | Fault Injection (`tb_i2c`) |
| REQ-I2CM-010 | `i2c_master_core` shall detect external bus activity (`bus_active`) and defer initial START until idle. | RTL & Unit (`tb_i2c`) |
| REQ-I2CM-011 | `i2c_master_core` FSM shall recover safely to `ST_IDLE`, release open-drain pins, and latch `fsm_err` on illegal state injection. | SEU Force (`tb_i2c`) |
| REQ-I2CS-001 | `i2c_slave_core` shall filter `scl_i`/`sda_i` and detect START, ReSTART, and STOP synchronously on `clk`. | Unit (`tb_i2c`), UVM |
| REQ-I2CS-002 | `i2c_slave_core` shall decode a programmable 7-bit address (`CFG[6:0]`) and ACK matching transfers. | Unit (`tb_i2c`), UVM |
| REQ-I2CS-003 | `i2c_slave_core` shall buffer RX/TX payloads via TX/RX FIFOs across multi-byte write/read bursts and ReSTART transitions. | Unit (`tb_i2c`), UVM |
| REQ-I2CS-004 | `i2c_slave_core` shall optionally hold `scl_oe_n = 0` (clock stretching) when TX FIFO is empty on read until TX is loaded. | Unit (`tb_i2c`) |
| REQ-I2CS-005 | `i2c_slave_core` shall abort stretch wait after `timeout_cycles`, latching `bus_timeout` and `tx_underrun`. | RTL & Code Review |
| REQ-I2CS-006 | `i2c_slave_core` FSM shall recover safely to `ST_IDLE`, release SCL/SDA, and latch `fsm_err` on illegal state injection. | SEU Force (`tb_i2c`) |
