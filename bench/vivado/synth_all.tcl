# =============================================================================
# Vivado 2022.2 Batch Script: Artix-7 (xc7a35tcpg236-1) OOC Synthesis
# Synthesizes all 5 APB3 peripheral cores plus the unified subsystem at 100 MHz
# (10.0 ns clock period) and emits utilization + timing summary reports.
# =============================================================================
set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir ".." ".."]]
set rtl_dir    [file join $repo_root "rtl"]
set xdc_file   [file join $repo_root "constraints" "serial_ip_timing.xdc"]
set rpt_dir    [file join $repo_root "build" "synth_reports"]

file mkdir $rpt_dir

set part "xc7a35tcpg236-1"
set rtl_files [list \
    [file join $rtl_dir "common" "do254_sync_ff.v"] \
    [file join $rtl_dir "common" "do254_rst_sync.v"] \
    [file join $rtl_dir "common" "do254_glitch_filter.v"] \
    [file join $rtl_dir "common" "do254_sync_fifo.v"] \
    [file join $rtl_dir "uart" "uart_baud_gen.v"] \
    [file join $rtl_dir "uart" "uart_tx.v"] \
    [file join $rtl_dir "uart" "uart_rx.v"] \
    [file join $rtl_dir "uart" "uart_core.v"] \
    [file join $rtl_dir "uart" "uart_apb_top.v"] \
    [file join $rtl_dir "spi" "spi_master_core.v"] \
    [file join $rtl_dir "spi" "spi_master_apb_top.v"] \
    [file join $rtl_dir "spi" "spi_slave_core.v"] \
    [file join $rtl_dir "spi" "spi_slave_apb_top.v"] \
    [file join $rtl_dir "i2c" "i2c_master_core.v"] \
    [file join $rtl_dir "i2c" "i2c_master_apb_top.v"] \
    [file join $rtl_dir "i2c" "i2c_slave_core.v"] \
    [file join $rtl_dir "i2c" "i2c_slave_apb_top.v"] \
    [file join $rtl_dir "serial_subsys_apb_top.v"] \
]

set tops {
    uart_apb_top
    spi_master_apb_top
    spi_slave_apb_top
    i2c_master_apb_top
    i2c_slave_apb_top
    serial_subsys_apb_top
}

foreach top_mod $tops {
    puts "=================================================================="
    puts "SYNTHESIZING OOC: $top_mod ($part @ 100 MHz)"
    puts "=================================================================="
    create_project -in_memory -part $part
    read_verilog $rtl_files
    synth_design -top $top_mod -part $part -mode out_of_context
    create_clock -name clk -period 10.000 [get_ports clk]
    source $xdc_file
    report_utilization -file [file join $rpt_dir "${top_mod}_util.rpt"]
    report_timing_summary -delay_type max -max_paths 5 -file [file join $rpt_dir "${top_mod}_timing.rpt"]
    close_project
}

puts "ALL 6 ARTIX-7 OOC REPORTS GENERATED IN: $rpt_dir"
