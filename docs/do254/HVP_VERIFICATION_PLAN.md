# Hardware Verification Plan (HVP)

## 1. Verification Strategy
Verification combines four complementary layers matching DO-254 DAL-A/B requirements-based verification principles:
1. **Static Lint & Synthesis Check**: Zero-warning compilation under Icarus Verilog `-g2005 -Wall` and ModelSim `vlog -lint`, followed by Vivado 2022.2 Artix-7 out-of-context synthesis (verifying 0 latches and positive setup slack at 100 MHz).
2. **Directed & Fault-Injection Unit Testbenches** (`tb_uart.sv`, `tb_spi.sv`, `tb_i2c.sv`): Verify every functional requirement plus physical line glitches, parity/frame/break errors, SPI underrun and premature CS abort, I2C NACK, multi-master arbitration loss, SCL stuck-low watchdog timeout, and **SEU illegal FSM state force** on every protocol state machine.
3. **UVM 1.2 Subsystem Verification** (`serial_uvm_pkg.sv`, `serial_uvm_tb.sv`): APB3 BFM agent + golden scoreboard + functional coverage collector running concurrent multi-peripheral traffic over `serial_subsys_apb_top`.
4. **Structural Code Coverage (`vcover` `sbcf`)**: Statement, Branch, Condition (FEC), and FSM State/Transition coverage collected via ModelSim `+cover=sbcf` across all test suites and merged into `results/coverage_summary.txt`.

## 2. Verification Suites

| Suite | Scope | Fault Injections Covered | Pass Criteria |
|---|---|---|---|
| `tb_uart` | `uart_apb_top` | RX start glitch, wrong parity, invalid stop bit (frame error), line break, TX & RX FSM illegal `3'd7` SEU | `TB_UART PASSED`, 0 APB/data errors, `fsm_err` latched & cleared |
| `tb_spi` | `spi_master_apb_top` <-> `spi_slave_apb_top` | Slave TX empty underrun, premature `cs_n` rise abort, Master `3'd7` & Slave `2'd3` SEU force | `TB_SPI PASSED`, all 4 `(CPOL, CPHA)` modes, MSB/LSB, `cs_hold` bursts |
| `tb_i2c` | `i2c_master_apb_top` <-> `i2c_slave_apb_top` | SCL 1-cycle glitch spike, NACK on unmapped address, rival master SDA arbitration loss, SCL stuck-low timeout, Master `4'd15` & Slave `3'd7` SEU | `TB_I2C PASSED`, Fm+/Fast/Std, ReSTART read, slave SCL stretching |
| `serial_uvm_tb` | `serial_subsys_apb_top` | Unmapped APB slot `pslverr`, concurrent UART+SPI+I2C transfers, `irq_vec[4:0]` assertion & drain clear | `serial_subsys_test PASSED`, 0 UVM errors, `100.00%` APB slot/RW coverage |
