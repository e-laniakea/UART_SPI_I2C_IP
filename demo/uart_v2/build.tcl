# Run one isolated image, no generated IP, no modifications to the user project.
if {[version -short] ne "2022.2"} {error "Vivado 2022.2 required"}
set here [file normalize [file dirname [info script]]]
set demo [file dirname $here]
set ip [file dirname $demo]
set which [lindex $argv 0]
set id [dict get {rate 52415435 uart 55415235 spi 53504935 i2c 49324335} $which]
set_param general.maxThreads 4
set srcs [concat [glob $ip/rtl/*.v] [glob $ip/rtl/*/*.v] $demo/common/demo_bridge.v $here/${which}_engine.v]
set defs [list ENGINE=${which}_engine IMAGE_ID=32'h$id]
if {$which eq "rate"} {lappend defs EXTERNAL_UART}
foreach f $srcs {read_verilog $f}
set fd [open selected_top.v w]
foreach def $defs {puts $fd "`define [string map {= { }} $def]"}
puts $fd "`include \"$here/matrix_top.v\""
close $fd
read_verilog selected_top.v
read_xdc $demo/common/board.xdc
synth_design -top matrix_top -part xc7a35tfgg484-2 -flatten_hierarchy rebuilt
report_utilization -file synth.rpt
opt_design
place_design
if {[get_property SLACK [get_timing_paths -max_paths 1]] < 0.55} {phys_opt_design}
route_design
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
if {$wns<0 || $whs<0} {
    phys_opt_design -directive AggressiveExplore
    set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
}
report_utilization -file utilization.rpt
report_timing_summary -report_unconstrained -file timing.rpt
report_drc -file drc.rpt
report_route_status -file routing.rpt
puts "MATRIX_TIMING $which WNS=$wns WHS=$whs"
if {$wns eq "" || $whs eq "" || $wns<0 || $whs<0} {error "Could not meet timing"}
write_bitstream -force $which.bit
puts "MATRIX_BUILT $which $id"
exit 0
