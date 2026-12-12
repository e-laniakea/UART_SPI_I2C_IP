# Vivado 2022.2, volatile JTAG loading only. No cfgmem commands.
if {[version -short] ne "2022.2"} {error "Vivado 2022.2 is required"}
set connected 0
set opened 0
if {[catch {
    open_hw_manager
    connect_hw_server -url localhost:3121
    set connected 1
    set targets [get_hw_targets -quiet]
    puts "BOARD_TARGETS $targets"
    if {[llength $targets] != 1} {error "Require one local JTAG cable, found [llength $targets]"}
    current_hw_target [lindex $targets 0]
    open_hw_target
    set opened 1
    set devices [get_hw_devices -quiet]
    puts "BOARD_DEVICES $devices"
    set matches [get_hw_devices -quiet -filter {PART == xc7a35t}]
    if {[llength $devices] != 1 || [llength $matches] != 1} {error "Expected one xc7a35t only"}
    set dev [lindex $matches 0]
    current_hw_device $dev
    refresh_hw_device -update_hw_probes false $dev
    if {[llength $argv] == 1} {
        set bit [file normalize [lindex $argv 0]]
        if {![file isfile $bit] || [file extension $bit] ne ".bit"} {error "No bitstream at $bit"}
        set_property PROGRAM.FILE $bit $dev
        set_property PROBES.FILE {} $dev
        set_property FULL_PROBES.FILE {} $dev
        program_hw_devices $dev
        refresh_hw_device -update_hw_probes false $dev
        # Bit labels vary by family and Vivado version. Read only properties
        # that the enumerated device actually provides. The Python host also
        # requires successful startup in the JTAG log and a matching UART ID.
        foreach prop [list_property $dev] {
            if {[regexp -nocase {^REGISTER\.CONFIG_STATUS\..*(DONE|EOS)} $prop]} {
                set value [get_property $prop $dev]
                puts "BOARD_STATUS $prop=$value"
                if {[string toupper $value] in {0 FALSE NO LOW}} {error "$prop low"}
            }
        }
        puts "BOARD_PROGRAM_OK $bit"
    } elseif {[llength $argv] != 0} {error "Usage: program.tcl ?bitstream?"}
    puts "BOARD_PROBE_OK $dev"
} err]} {
    puts stderr "BOARD_HW_ERROR $err"
    if {$opened} {catch {close_hw_target}}
    if {$connected} {catch {disconnect_hw_server}}
    catch {close_hw_manager}
    exit 1
}
close_hw_target
disconnect_hw_server
close_hw_manager
exit 0
