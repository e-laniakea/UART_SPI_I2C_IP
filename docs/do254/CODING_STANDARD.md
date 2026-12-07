# DO-254 RTL Coding Standard Compliance

| Rule ID | Guideline | Enforcement in `UART_SPI_I2C_IP` | Verification Evidence |
|---|---|---|---|
| RULE-01 | Single synchronous clock domain per core; no internal generated or gated clocks | UART baud uses `tick_16x` enable pulse; SPI SCLK & I2C SCL are registered logic driven by `clk`; SPI/I2C slaves run 100% on `clk` | Vivado `check_timing`: 0 `no_clock`, 0 `generated_clocks`, 0 `multiple_clock` |
| RULE-02 | Async-assert / sync-deassert reset bridge with `rst_busy` | `do254_rst_sync` instantiated at every `*_apb_top` boundary | `tb_uart`, `tb_spi`, `tb_i2c`, `serial_uvm_tb` |
| RULE-03 | Synchronize all asynchronous external inputs (`ASYNC_REG = TRUE`) | `do254_sync_ff` (`STAGES >= 2`, `SHREG_EXTRACT = NO`) on `rxd`, SPI `miso`/`cs_n`/`sclk`/`mosi`, I2C `scl_i`/`sda_i` | `rtl/common/do254_sync_ff.v` |
| RULE-04 | Digital glitch filtering on noisy open-drain buses | 3-stage consensus filter `do254_glitch_filter` on I2C `scl`/`sda`; 3-sample majority vote on UART `rxd` | `tb_i2c` (SCL spike), `tb_uart` (start glitch) |
| RULE-05 | Zero inferred latches; complete `case` default assignments | All combinational APB read muxes assign default values at block entry; every `case` has `default` | `iverilog -g2005 -Wall` (0 warnings), `vlog -lint` (0 warnings), Vivado OOC (0 latches across all 6 tops) |
| RULE-06 | Safe FSMs with unused encodings and SEU recovery to `IDLE` | Explicit `default:` resets outputs, returns to `IDLE`, and pulses `fsm_err` (`STATUS[23]`) | SEU `force`/`release` injection in `tb_uart`, `tb_spi`, `tb_i2c` |
| RULE-07 | Zero internal `inout` ports | I2C cores expose explicit `*_i`, `*_o`, `*_oe_n`; SPI Slave exposes `spi_miso_o`, `spi_miso_oe_n` | Vivado OOC synthesis reports |
