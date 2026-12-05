# First RFSoC: IFFT, cyclic prefix, and 700.03125 MHz mix in programmable logic.
# Writes bitstream/p145b_wideband_iq_pl_mod.bit
# The playback block design is restored at the end so the project still builds it.

set p145b_root {C:/Users/ghali/Downloads/P145b/p145b-wideband-tx}
set proj       [file join $p145b_root vivado_rfsoc4x2 vivado_rfsoc4x2.xpr]
set out_dir    [file join $p145b_root bitstream]
set bit_out    [file join $out_dir p145b_wideband_iq_pl_mod.bit]
set hwh_out    [file join $out_dir p145b_wideband_iq_pl_mod.hwh]
set shift_mem  [file normalize [file join $p145b_root artifacts ssr_axis_iq_shift.mem]]

foreach forbidden {p145b_wideband_tx.bit p145b_wideband_iq.bit p145b_wideband_iq_shift.bit p145b_wideband_iq_rx.bit p145b_wideband_iq_rx_sense.bit} {
    if {[file tail $bit_out] eq $forbidden} {
        puts "BUILD_STOPPED refusing to overwrite $forbidden"
        exit 1
    }
}

proc p145b_axis {cell cands} {
    foreach n $cands {
        if {[llength [get_bd_intf_pins -quiet $cell/$n]]} { return $cell/$n }
    }
    error "No AXIS pin on $cell from {$cands}"
}

proc restore_playback {} {
    if {[llength [get_projects -quiet]] == 0} { return }
    if {[llength [current_bd_design -quiet]] == 0} { return }
    if {[llength [get_bd_cells -quiet pl_mod]]} {
        foreach pin [get_bd_intf_pins -quiet pl_mod/*] {
            set nets [get_bd_intf_nets -quiet -of_objects $pin]
            if {[llength $nets]} { delete_bd_objs $nets }
        }
        delete_bd_objs [get_bd_cells pl_mod]
    }
    set split_s [p145b_axis ssr_iq_split {s_axis S_AXIS}]
    set play_axis [p145b_axis ssr_playback {m_axis M_AXIS}]
    if {[llength [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins $split_s]]] == 0} {
        connect_bd_intf_net [get_bd_intf_pins $play_axis] [get_bd_intf_pins $split_s]
    }
    if {[file exists $::shift_mem]} {
        set_property CONFIG.G_MEM_FILE $::shift_mem [get_bd_cells ssr_playback]
    }
    validate_bd_design
    save_bd_design
}

open_project $proj
open_bd_design [get_files rfsoc_ofdm.bd]
current_bd_design [get_bd_designs rfsoc_ofdm]

if {[catch {
    add_files -norecurse [list \
        [file join $p145b_root hdl pl_ofdm_mod.v] \
        [file join $p145b_root hdl fft2048.v] \
    ]
    set inc [get_property include_dirs [current_fileset]]
    lappend inc [file join $p145b_root hdl]
    set_property include_dirs $inc [current_fileset]
    add_files -norecurse [list \
        [file join $p145b_root hdl fft_twiddles.vh] \
        [file join $p145b_root hdl tx_grid.vh] \
        [file join $p145b_root hdl cos_q15_1024.vh] \
    ]
    set_property file_type {Verilog Header} [get_files {fft_twiddles.vh tx_grid.vh cos_q15_1024.vh}]
    update_compile_order -fileset sources_1

    if {[llength [get_bd_cells -quiet pl_mod]]} {
        delete_bd_objs [get_bd_cells pl_mod]
    }
    set play_axis [p145b_axis ssr_playback {m_axis M_AXIS}]
    set split_s [p145b_axis ssr_iq_split {s_axis S_AXIS}]
    set old_net [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins $split_s]]
    if {[llength $old_net]} { delete_bd_objs $old_net }

    set pl_mod [create_bd_cell -type module -reference pl_ofdm_mod pl_mod]
    set_property CONFIG.G_SSR {8} $pl_mod
    set_property CONFIG.G_BEATS {2560} $pl_mod
    connect_bd_net [get_bd_pins rfdc/clk_dac2] [get_bd_pins pl_mod/aclk]
    connect_bd_net [get_bd_pins proc_sys_reset_clk_dac_2/peripheral_aresetn] [get_bd_pins pl_mod/aresetn]
    connect_bd_net [get_bd_pins xlconstant_ssr_en/dout] [get_bd_pins pl_mod/enable]
    set mod_axis [p145b_axis pl_mod {m_axis M_AXIS}]
    connect_bd_intf_net [get_bd_intf_pins $mod_axis] [get_bd_intf_pins $split_s]
    validate_bd_design
    save_bd_design
    puts "BD_VALIDATE_OK"

    reset_run synth_1
    reset_run impl_1
    launch_runs impl_1 -to_step write_bitstream -jobs 4
    wait_on_run impl_1
    set impl_status [get_property STATUS [get_runs impl_1]]
    set impl_wns [get_property STATS.WNS [get_runs impl_1]]
    puts "IMPL_STATUS $impl_status"
    puts "IMPL_WNS $impl_wns"
    if {$impl_status ne "write_bitstream Complete!"} {
        error "implementation status: $impl_status"
    }
    if {$impl_wns < 0} {
        error "timing not met, WNS $impl_wns"
    }
    set impl_dir [get_property DIRECTORY [get_runs impl_1]]
    set built_bit [glob -nocomplain [file join $impl_dir *.bit]]
    if {$built_bit eq ""} { error "bitstream file missing" }
    file mkdir $out_dir
    file copy -force [lindex $built_bit 0] $bit_out
    set built_hwh [glob -nocomplain [file join $p145b_root vivado_rfsoc4x2 vivado_rfsoc4x2.gen sources_1 bd rfsoc_ofdm hw_handoff *.hwh]]
    if {$built_hwh ne ""} {
        file copy -force [lindex $built_hwh 0] $hwh_out
    }
    puts "BITSTREAM_DONE $bit_out"
} err]} {
    puts "BUILD_STOPPED $err"
    catch {restore_playback}
    catch {close_project}
    exit 1
}

catch {restore_playback}
close_project
exit 0
