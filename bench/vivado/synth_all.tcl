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
set rtl_files [lsort [glob $rtl_dir/*/*.v $rtl_dir/*.v]]

set tops {
    serial_subsys_apb_top
    uart_apb_top
    spi_master_apb_top
    spi_slave_apb_top
    i2c_master_apb_top
    i2c_slave_apb_top
}

if {$argc > 0} {
    foreach name $argv {
        if {$name ni $tops} {error "Unknown OOC top $name"}
    }
    set tops $argv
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
    report_timing_summary -delay_type min_max -max_paths 5 -file [file join $rpt_dir "${top_mod}_timing.rpt"]
    check_timing -verbose -file [file join $rpt_dir "$top_mod.check.rpt"]
    report_exceptions -file [file join $rpt_dir "$top_mod.exceptions.rpt"]
    puts "SYNC $top_mod [llength $sync_pins] [llength $rst_pins] [llength $async_in]"
    if {[llength $sync_pins] != [llength $async_in] || ![llength $sync_pins] || [llength $rst_pins] != 2} {
        error "Unexpected CDC/RDC endpoints at $top_mod"
    }
    if {$top_mod eq "serial_subsys_apb_top"} {
        write_verilog -mode funcsim -force [file join $rpt_dir serial_funcsim.v]
        write_checkpoint -force [file join $rpt_dir serial.dcp]
        report_methodology -file [file join $rpt_dir methodology.rpt]
    }
    close_project
}

puts "Generated [llength $tops] Artix-7 OOC reports in $rpt_dir"
