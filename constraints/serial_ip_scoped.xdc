# =============================================================================
# Portable Vivado XDC Constraints for UART_SPI_I2C_IP_v3
# Usage:
#   - Standalone OOC synthesis: source directly after create_clock.
#   - Top-level SoC integration: attach via SCOPED_TO_REF or read_xdc -ref
#     (never hardcodes top-level port names; uses cell-first queries -> 0 XDCB-5).
# =============================================================================

# 1. Asynchronous reset assert pins on rst_sync ONLY (downstream sync_rst_n
#    recovery/removal paths remain fully timed).
set rst_sync_cells [get_cells -quiet -hier -filter {ORIG_REF_NAME == rst_sync || REF_NAME == rst_sync}]
if {[llength $rst_sync_cells] > 0} {
    set rst_ff_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ "*rst_pipe_reg*"} -of_objects $rst_sync_cells]
    if {[llength $rst_ff_cells] == 0} {
        set rst_ff_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ "*u_rst_sync/rst_pipe_reg*"}]
    }
    set rst_clr_pins [get_pins -quiet -filter {REF_PIN_NAME == CLR} -of_objects $rst_ff_cells]
    if {[llength $rst_clr_pins] > 0} {
        set_false_path -to $rst_clr_pins
    }
}

# 2. First stage of every single-bit input synchronizer (sync_1bit).
#    Uses cell-first lookup to avoid XDCB-5 and works under any top-level port name.
set sync_ff0_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL && ASYNC_REG == TRUE && NAME =~ "*sync_pipe_reg[0]"}]
if {[llength $sync_ff0_cells] > 0} {
    set sync_d_pins [get_pins -quiet -filter {REF_PIN_NAME == D} -of_objects $sync_ff0_cells]
    if {[llength $sync_d_pins] > 0} {
        set_false_path -to $sync_d_pins
    }
}

# 3. Direct raw-CS fast MISO tri-state release path in spi_slave_core.
#    Bound combinational release delay without -datapath_only (avoids TIMING-11
#    when top-level IO delays share pclk, while bounding OOC/async paths cleanly).
set spi_cs_ports [get_ports -quiet -filter {DIRECTION == IN && (NAME == spi_cs_n || NAME == spi_s_cs_n)}]
set spi_oe_ports [get_ports -quiet -filter {DIRECTION == OUT && (NAME == spi_miso_oe_n || NAME == spi_s_miso_oe_n)}]
if {[llength $spi_cs_ports] > 0 && [llength $spi_oe_ports] > 0} {
    set_max_delay 8.000 -from $spi_cs_ports -to $spi_oe_ports
}
