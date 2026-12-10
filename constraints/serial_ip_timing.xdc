# =============================================================================
# Scoped Vivado XDC Timing Constraints for UART_SPI_I2C_IP
# Constrains asynchronous reset pins into do254_rst_sync and input synchronizer
# chains tagged with ASYNC_REG = TRUE.
# =============================================================================
set rst_pins [get_pins -quiet -hier -filter {NAME =~ "*u_rst_sync/rst_pipe_reg*/CLR"}]
if {[llength $rst_pins] > 0} {
    set_false_path -to $rst_pins
}
set sync_pins [get_pins -quiet -hier -filter {NAME =~ "*u_*_sync/sync_pipe_reg[0]*/D"}]
if {[llength $sync_pins] > 0} {
    set_false_path -to $sync_pins
}
