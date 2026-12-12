# Standalone invocation from the IP's demo/ directory, Vivado 2022.2
# vivado -mode batch -source build.tcl
# -tclargs create makes a fresh project under vivado/ if missing.
# -tclargs prj builds the checked-in prj/ project, including its project settings.
set root [file normalize [file dirname [info script]]]
set ip [file dirname $root]
set names [glob -directory $root -tails *_demo.v]
if {[llength $names] != 1} {error "Expected one demo top"}
set kind [lindex [split [lindex $names 0] _] 0]
if {$kind ni {serial fft fifo}} {error "Unexpected demo name"}
set top ${kind}_demo
set action [expr {$argc == 0 ? "build" : [lindex $argv 0]}]
if {$argc > 1 || $action ni {create build prj}} {error "Expected create, build or prj"}
set dir [file join $root [expr {$action eq "prj" ? "prj" : "vivado"}]]
set rep $root/reports
set_param general.maxThreads 4
file mkdir $rep
if {![string match "2022.*" [version -short]]} {error "Use Vivado 2022.x"}
if {[file exists $dir/$top.xpr]} {
    open_project $dir/$top.xpr
    if {[get_property PART [current_project]] ne "xc7a35tfgg484-2" || [get_property TOP [current_fileset]] ne $top} {error "Unexpected project"}
    if {$action ne "create"} {reset_run synth_1}
} else {
    create_project $top $dir -part xc7a35tfgg484-2
    set rtl [lsort [glob $ip/rtl/*.v]]
    if {$kind eq "serial"} {lappend rtl {*}[lsort [glob $ip/rtl/*/*.v]]}
    add_files -norecurse [concat $rtl [list $root/common/demo_bridge.v $root/${kind}_backend.v $root/$top.v]]
    if {$kind eq "fft"} {set_property include_dirs [list $ip/rtl/include] [current_fileset]}
    set_property top $top [current_fileset]
    add_files -fileset constrs_1 -norecurse $root/common/board.xdc
    if {$kind eq "serial"} {add_files -fileset constrs_1 -norecurse $root/serial.xdc}
}
update_compile_order -fileset sources_1
if {$action eq "create"} {
    puts "DEMO_PROJECT $dir/$top.xpr"
    close_project
    exit 0
}
launch_runs impl_1 -to_step write_bitstream -jobs 2
wait_on_run impl_1
foreach run {synth_1 impl_1} {
    puts "BOARD_RUN $run [get_property STATUS [get_runs $run]]"
    if {[get_property PROGRESS [get_runs $run]] ne "100%"} {error "$run failed, inspect $dir/$top.runs/$run/runme.log"}
}
open_run impl_1
report_utilization -file $rep/utilization.rpt
report_timing_summary -report_unconstrained -file $rep/timing.rpt
report_drc -file $rep/drc.rpt
report_io -file $rep/io.rpt
if {$kind eq "fifo"} {
    report_cdc -details -file $rep/cdc.rpt
    report_bus_skew -file $rep/skew.rpt
}
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "BOARD_TIMING $top WNS=$wns WHS=$whs"
if {$wns eq "" || $whs eq "" || $wns<0 || $whs<0} {error "Timing not met"}
set bit [file join [get_property DIRECTORY [get_runs impl_1]] $top.bit]
if {![file exists $bit]} {error "Missing bitstream"}
file copy -force $bit $root/$top.bit
set f [open $rep/timing.csv w]
puts $f "top,wns_ns,whs_ns"
puts $f "$top,$wns,$whs"
close $f
puts "BOARD_BUILD_OK $top"
close_project
exit 0
