if {[version -short] ne "2022.2"} {error "Vivado 2022.2 required"}
set here [file normalize [file dirname [info script]]]
set demo [file dirname $here]
set mode [lindex $argv 0]
set bus [expr {$mode eq "uart" ? "uart" : "i2c"}]
set ip [file dirname $demo]
set_param general.maxThreads 3
foreach s [concat [glob $ip/rtl/common/*.v] [glob $ip/rtl/$bus/*.v] $demo/common/demo_bridge.v $ip/tb/rev4/${mode}_device.v] {read_verilog $s}
file copy $here/edge_top.v edge_top.v
read_verilog edge_top.v
read_xdc $demo/common/board.xdc
synth_design -top edge_top -part xc7a35tfgg484-2 -flatten_hierarchy rebuilt
report_utilization -file synth.rpt
opt_design
place_design
phys_opt_design
route_design
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
report_timing_summary -report_unconstrained -file timing.rpt
report_utilization -file utilization.rpt
report_route_status -file routing.rpt
report_drc -file drc.rpt
puts "EDGE_TIMING $wns $whs"
if {$wns eq "" || $whs eq "" || $wns<0 || $whs<0} {error "Timing failed"}
write_bitstream -force edges.bit
puts "EDGE_BUILT"
exit 0
