# =============================================================================
# Scoped Vivado XDC Timing Constraints for UART_SPI_I2C_IP
# Constrains asynchronous reset pins into do254_rst_sync and input synchronizer
# chains tagged with ASYNC_REG = TRUE.
# =============================================================================
set rst_pins [get_pins -quiet -hier -filter {NAME =~ "*u_rst_sync/rst_pipe_reg*/CLR"}]
if {[llength $rst_pins] > 0} {
    set_false_path -from [get_ports rst_n] -to $rst_pins
}
set sync_pins [get_pins -quiet -hier -filter {NAME =~ "*u_*_sync/sync_pipe_reg[0]*/D"}]
# Match only off-chip sources. Internal feedback and later stages stay timed.
set async_in [get_ports -quiet {rxd uart_rxd spi_miso spi_m_miso spi_cs_n spi_s_cs_n spi_sclk spi_s_sclk spi_mosi spi_s_mosi scl_i sda_i i2c_m_scl_i i2c_m_sda_i i2c_s_scl_i i2c_s_sda_i} -filter {DIRECTION == IN}]
if {[llength $sync_pins] > 0 && [llength $async_in] > 0} {
    set_false_path -from $async_in -to $sync_pins
}
