# =============================================================================
# Vivado 2022.2 Artix-7 OOC + Virtual-IO Synthesis & SEU Netlist Export Script
# Synthesizes all 7 builds (6 default tops + serial_subsys_apb_safe with
# -verilog_define SERIAL_SAFE_FSM=1), writes results/hardware_metrics.csv,
# and exports build/vivado/serial_safe_funcsim.v for 306-vector UNISIM SEU check.
# =============================================================================
set script_dir [file dirname [file normalize [info script]]]
set root_dir   [file normalize [file join $script_dir ..]]
set rtl_dir    [file join $root_dir rtl]
set xdc_file   [file join $root_dir constraints serial_ip_scoped.xdc]
set out_dir    [file join $root_dir build vivado]
set res_dir    [file join $root_dir results]
file mkdir $out_dir
file mkdir $res_dir

set part "xc7a35tcpg236-1"
set period_ns 10.000

set rtl_files [list \
    [file join $rtl_dir common rst_sync.v] \
    [file join $rtl_dir common sync_1bit.v] \
    [file join $rtl_dir common glitch_filter.v] \
    [file join $rtl_dir common sync_fifo.v] \
    [file join $rtl_dir common apb_reg_if.v] \
    [file join $rtl_dir uart uart_baud_gen.v] \
    [file join $rtl_dir uart uart_tx.v] \
    [file join $rtl_dir uart uart_rx.v] \
    [file join $rtl_dir uart uart_core.v] \
    [file join $rtl_dir uart uart_apb.v] \
    [file join $rtl_dir spi spi_master_core.v] \
    [file join $rtl_dir spi spi_master_apb.v] \
    [file join $rtl_dir spi spi_slave_core.v] \
    [file join $rtl_dir spi spi_slave_apb.v] \
    [file join $rtl_dir i2c i2c_master_core.v] \
    [file join $rtl_dir i2c i2c_master_apb.v] \
    [file join $rtl_dir i2c i2c_slave_core.v] \
    [file join $rtl_dir i2c i2c_slave_apb.v] \
    [file join $rtl_dir serial_subsys_apb.v] \
]

# {build_tag top_module safe_fsm_flag}
set builds [list \
    [list uart_apb               uart_apb          0] \
    [list spi_master_apb         spi_master_apb    0] \
    [list spi_slave_apb          spi_slave_apb     0] \
    [list i2c_master_apb         i2c_master_apb    0] \
    [list i2c_slave_apb          i2c_slave_apb     0] \
    [list serial_subsys_apb      serial_subsys_apb 0] \
    [list serial_subsys_apb_safe serial_subsys_apb 1] \
]

set csv_path [file join $res_dir hardware_metrics.csv]
set csv_fh [open $csv_path "w"]
puts $csv_fh "top,part,luts,ffs,lutram,bram,dsp,latches,ooc_wns_ns,ooc_whs_ns,ooc_fmax_mhz,io_wns_ns,io_fmax_mhz,xdcb5_warns,ooc_crit_warns,io_meth_warns,rst_clr_matched,sync_d_matched"

proc parse_util {rpt_file pattern} {
    set fh [open $rpt_file "r"]
    set val 0
    while {[gets $fh line] >= 0} {
        if {[regexp $pattern $line -> m]} {
            set val [string trim $m]
            break
        }
    }
    close $fh
    return $val
}

proc count_pattern {rpt_file pattern} {
    set fh [open $rpt_file "r"]
    set cnt 0
    while {[gets $fh line] >= 0} {
        if {[regexp $pattern $line]} {
            incr cnt
        }
    }
    close $fh
    return $cnt
}

foreach b $builds {
    set tag       [lindex $b 0]
    set top       [lindex $b 1]
    set safe_fsm  [lindex $b 2]

    puts "======================================================================"
    puts "  Synthesizing $tag (top=$top, safe_fsm=$safe_fsm) on $part"
    puts "======================================================================"

    create_project -in_memory -part $part
    set_property include_dirs [list [file join $rtl_dir common]] [current_fileset]
    foreach f $rtl_files {
        read_verilog $f
    }

    if {$safe_fsm} {
        synth_design -top $top -part $part -mode out_of_context -verilog_define SERIAL_SAFE_FSM=1
        # Export functional UNISIM gate-level netlist for 306-vector SEU fault injection
        write_verilog -force -mode funcsim [file join $out_dir "serial_safe_funcsim.v"]
    } else {
        synth_design -top $top -part $part -mode out_of_context
    }

    # Base clock + portable scoped XDC
    create_clock -name pclk -period $period_ns [get_ports clk]
    source $xdc_file

    set n_rst_clr [expr {[info exists rst_clr_pins] ? [llength $rst_clr_pins] : 0}]
    set n_sync_d  [expr {[info exists sync_d_pins]  ? [llength $sync_d_pins]  : 0}]
    puts "  \[XDC CHECK\] $tag: rst_clr_pins=$n_rst_clr  sync_d_pins=$n_sync_d"

    set rpt_util [file join $out_dir "${tag}_util.rpt"]
    set rpt_tim  [file join $out_dir "${tag}_timing_ooc.rpt"]
    set rpt_meth [file join $out_dir "${tag}_methodology_ooc.rpt"]
    set rpt_exc  [file join $out_dir "${tag}_exceptions.rpt"]

    report_utilization -file $rpt_util
    report_timing_summary -delay_type min_max -max_paths 5 -file $rpt_tim
    report_methodology -file $rpt_meth
    report_exceptions -file $rpt_exc

    set luts    [parse_util $rpt_util {\|\s*Slice LUTs\*\s*\|\s*([0-9]+)\s*\|}]
    set ffs     [parse_util $rpt_util {\|\s*Slice Registers\s*\|\s*([0-9]+)\s*\|}]
    set lutram  [parse_util $rpt_util {\|\s*LUT as Memory\s*\|\s*([0-9]+)\s*\|}]
    set bram    [parse_util $rpt_util {\|\s*Block RAM Tile\s*\|\s*([0-9\.]+)\s*\|}]
    set dsp     [parse_util $rpt_util {\|\s*DSPs\s*\|\s*([0-9]+)\s*\|}]
    set latches [parse_util $rpt_util {\|\s*Register as Latch\s*\|\s*([0-9]+)\s*\|}]

    set tp_max [get_timing_paths -max_paths 1 -setup]
    set tp_min [get_timing_paths -max_paths 1 -hold]
    set ooc_wns [expr {[llength $tp_max] > 0 ? [get_property SLACK $tp_max] : 0.0}]
    set ooc_whs [expr {[llength $tp_min] > 0 ? [get_property SLACK $tp_min] : 0.0}]
    set ooc_fmax [format "%.2f" [expr {1000.0 / ($period_ns - $ooc_wns)}]]

    set xdcb5_cnt [count_pattern $rpt_meth {XDCB-5}]
    set crit_cnt  [count_pattern $rpt_meth {Critical Warning}]

    # Apply realistic 2.0 ns virtual IO boundary delays to verify boundary Fmax & 0 Methodology violations
    set in_ports  [get_ports -filter {DIRECTION == IN && NAME != clk}]
    set out_ports [get_ports -filter {DIRECTION == OUT}]
    set_input_delay  -clock pclk -max 2.000 $in_ports
    set_input_delay  -clock pclk -min 0.500 $in_ports
    set_output_delay -clock pclk -max 2.000 $out_ports
    set_output_delay -clock pclk -min 0.500 $out_ports

    set rpt_tim_io  [file join $out_dir "${tag}_timing_io.rpt"]
    set rpt_meth_io [file join $out_dir "${tag}_methodology_io.rpt"]
    report_timing_summary -delay_type min_max -max_paths 5 -file $rpt_tim_io
    report_methodology -file $rpt_meth_io

    set tp_io [get_timing_paths -max_paths 1 -setup]
    set io_wns [expr {[llength $tp_io] > 0 ? [get_property SLACK $tp_io] : 0.0}]
    set io_fmax [format "%.2f" [expr {1000.0 / ($period_ns - $io_wns)}]]
    set io_meth_cnt [parse_util $rpt_meth_io {Violations found:\s*([0-9]+)}]

    puts [format "  \[RESULT\] %-22s LUT=%4d FF=%4d LUTRAM=%3d BRAM=%s Latch=%d | OOC WNS=%.3fns (%.2f MHz) | IO WNS=%.3fns (%.2f MHz) | XDCB-5=%d Meth(IO)=%d" \
        $tag $luts $ffs $lutram $bram $latches $ooc_wns $ooc_fmax $io_wns $io_fmax $xdcb5_cnt $io_meth_cnt]

    puts $csv_fh [format "%s,%s,%s,%s,%s,%s,%s,%s,%.3f,%.3f,%s,%.3f,%s,%d,%d,%d,%d,%d" \
        $tag $part $luts $ffs $lutram $bram $dsp $latches $ooc_wns $ooc_whs $ooc_fmax $io_wns $io_fmax $xdcb5_cnt $crit_cnt $io_meth_cnt $n_rst_clr $n_sync_d]

    unset -nocomplain rst_clr_pins sync_d_pins
    close_project
}

close $csv_fh
puts "=== Vivado 7-Build Sign-Off Complete: $csv_path ==="
