# Full-size video transmitter with I and Q on one fabric clock, plus PL SYSREF.
#
# There is no iq_q_cc here. ssr_iq_split feeds DAC tile 0 directly and tile 0
# takes its AXI-Stream clock from clk_dac2, like tile 2, so the RFDC tile FIFO
# does the clock crossing. An async converter on Q leaves Q about 27 beats
# (~218 samples) behind I, because tile 2 starts before tile 0.
# Uses pl_ofdm_mod_video with multi-tile sync enabled. The PL SYSREF pins
# (pl_sysref_4x2.xdc) go through an IBUFDS and BUFG to rfdc/user_sysref_dac.
#
# Writes bitstream/p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit (+ .hwh), then
# puts the block design back (iq_q_cc, tile 0 on clk_dac0, MTS off, no PL SYSREF, pl_ofdm_mod).

set p145b_root {C:/Users/ghali/Downloads/P145b/p145b-wideband-tx}
set proj       [file join $p145b_root vivado_rfsoc4x2 vivado_rfsoc4x2.xpr]
set out_dir    [file join $p145b_root bitstream]
set bit_out    [file join $out_dir p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit]
set hwh_out    [file join $out_dir p145b_wideband_iq_pl_mod_video_onefclk_plsys.hwh]

foreach forbidden {p145b_wideband_tx.bit p145b_wideband_iq.bit p145b_wideband_iq_shift.bit p145b_wideband_iq_pl_mod.bit p145b_wideband_iq_pl_mod_video.bit p145b_wideband_iq_pl_mod_video_clean.bit p145b_wideband_iq_pl_mod_video_sync.bit p145b_wideband_iq_pl_mod_video_mts.bit p145b_wideband_iq_pl_mod_video_onefclk.bit p145b_wideband_iq_rx.bit p145b_wideband_iq_rx_sense.bit p145b_wideband_iq_rx_multiframe.bit p145b_wideband_iq_rx_isac_SOFT.bit} {
    if {[file tail $bit_out] eq $forbidden} {
        puts "BUILD_STOPPED refusing to overwrite $forbidden"
        exit 1
    }
}
foreach mem {tx_video_re.mem tx_video_im.mem} {
    if {![file exists [file join $p145b_root artifacts $mem]]} {
        puts "BUILD_STOPPED missing artifacts/$mem"
        exit 1
    }
}

proc p145b_axis {cell cands} {
    foreach n $cands {
        if {[llength [get_bd_intf_pins -quiet $cell/$n]]} { return $cell/$n }
    }
    error "No AXIS pin on $cell from {$cands}"
}

proc drop_intf {pin} {
    foreach net [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins -quiet $pin]] {
        delete_bd_objs $net
    }
}

proc drop_pin_nets {pin} {
    set p [get_bd_pins -quiet $pin]
    if {[llength $p] == 0} { return }
    foreach net [get_bd_nets -quiet -of_objects $p] {
        delete_bd_objs $net
    }
}

# Move one pin to another net without deleting the rest of the old net.
proc move_pin {pin src} {
    set p [get_bd_pins $pin]
    foreach net [get_bd_nets -quiet -of_objects $p] {
        disconnect_bd_net $net $p
    }
    connect_bd_net [get_bd_pins $src] $p
}

proc use_mod {refname} {
    if {[llength [get_bd_cells -quiet pl_mod]]} {
        delete_bd_objs [get_bd_cells pl_mod]
    }
    set pl_mod [create_bd_cell -type module -reference $refname pl_mod]
    set_property CONFIG.G_SSR {8} $pl_mod
    set_property CONFIG.G_BEATS {2560} $pl_mod
    connect_bd_net [get_bd_pins rfdc/clk_dac2] [get_bd_pins pl_mod/aclk]
    connect_bd_net [get_bd_pins proc_sys_reset_clk_dac_2/peripheral_aresetn] [get_bd_pins pl_mod/aresetn]
    connect_bd_net [get_bd_pins xlconstant_ssr_en/dout] [get_bd_pins pl_mod/enable]
    set split_s [p145b_axis ssr_iq_split {s_axis S_AXIS}]
    set mod_axis [p145b_axis pl_mod {m_axis M_AXIS}]
    connect_bd_intf_net [get_bd_intf_pins $mod_axis] [get_bd_intf_pins $split_s]
    puts "BD_CELL $refname"
}


proc install_pl_sysref {} {
    if {[llength [get_bd_ports -quiet pl_sysref_clk_p]] == 0} {
        create_bd_port -dir I pl_sysref_clk_p
        create_bd_port -dir I pl_sysref_clk_n
    }
    if {[llength [get_bd_cells -quiet pl_sysref_ibuf]] == 0} {
        set ibuf [create_bd_cell -type ip -vlnv xilinx.com:ip:util_ds_buf:2.2 pl_sysref_ibuf]
        set_property CONFIG.C_BUF_TYPE {IBUFDS} $ibuf
    }
    if {[llength [get_bd_cells -quiet pl_sysref_bufg]] == 0} {
        set bufg [create_bd_cell -type ip -vlnv xilinx.com:ip:util_ds_buf:2.2 pl_sysref_bufg]
        set_property CONFIG.C_BUF_TYPE {BUFG} $bufg
    }
    connect_bd_net [get_bd_ports pl_sysref_clk_p] [get_bd_pins pl_sysref_ibuf/IBUF_DS_P]
    connect_bd_net [get_bd_ports pl_sysref_clk_n] [get_bd_pins pl_sysref_ibuf/IBUF_DS_N]
    connect_bd_net [get_bd_pins pl_sysref_ibuf/IBUF_OUT] [get_bd_pins pl_sysref_bufg/BUFG_I]
    connect_bd_net [get_bd_pins pl_sysref_bufg/BUFG_O] [get_bd_pins rfdc/user_sysref_dac]
    puts "PL_SYSREF connected to rfdc/user_sysref_dac"
}

proc regen_wrapper {} {
    # The imported rfsoc_ofdm_wrapper.vhd is the synthesis top. Added BD ports
    # are tied to constants unless this file is regenerated.
    make_wrapper -files [get_files rfsoc_ofdm.bd] -top -import -force
    set_property top rfsoc_ofdm_wrapper [current_fileset]
    update_compile_order -fileset sources_1
    puts "WRAPPER regenerated"
}

proc remove_pl_sysref {} {
    foreach pin {rfdc/user_sysref_dac pl_sysref_bufg/BUFG_I pl_sysref_bufg/BUFG_O pl_sysref_ibuf/IBUF_OUT pl_sysref_ibuf/IBUF_DS_P pl_sysref_ibuf/IBUF_DS_N} {
        set p [get_bd_pins -quiet $pin]
        if {[llength $p] == 0} { continue }
        foreach net [get_bd_nets -quiet -of_objects $p] {
            catch {delete_bd_objs $net}
        }
    }
    foreach cell {pl_sysref_bufg pl_sysref_ibuf} {
        if {[llength [get_bd_cells -quiet $cell]]} {
            delete_bd_objs [get_bd_cells $cell]
        }
    }
    foreach port {pl_sysref_clk_p pl_sysref_clk_n} {
        if {[llength [get_bd_ports -quiet $port]]} {
            delete_bd_objs [get_bd_ports $port]
        }
    }
    puts "PL_SYSREF removed"
}

proc set_mts {enabled} {
    set_property -dict [list \
        CONFIG.DAC0_Multi_Tile_Sync $enabled \
        CONFIG.DAC2_Multi_Tile_Sync $enabled \
    ] [get_bd_cells rfdc]
    puts "MTS $enabled"
}

proc install_one_fclk {} {
    if {[llength [get_bd_cells -quiet iq_pair_fifo]]} {
        delete_bd_objs [get_bd_cells iq_pair_fifo]
    }
    if {[llength [get_bd_cells -quiet iq_q_cc]]} {
        delete_bd_objs [get_bd_cells iq_q_cc]
    }
    drop_intf [p145b_axis ssr_iq_split {m_q_axis M_Q_AXIS}]
    drop_intf rfdc/s00_axis
    connect_bd_intf_net [get_bd_intf_pins [p145b_axis ssr_iq_split {m_q_axis M_Q_AXIS}]] [get_bd_intf_pins rfdc/s00_axis]
    move_pin rfdc/s0_axis_aclk rfdc/clk_dac2
    move_pin rfdc/s0_axis_aresetn proc_sys_reset_clk_dac_2/peripheral_aresetn
    puts "ONE_FCLK installed (tile 0 AXIS on clk_dac2, no iq_q_cc)"
}

proc restore_q_cc {} {
    if {[llength [get_bd_cells -quiet iq_pair_fifo]]} {
        delete_bd_objs [get_bd_cells iq_pair_fifo]
    }
    move_pin rfdc/s0_axis_aclk rfdc/clk_dac0
    move_pin rfdc/s0_axis_aresetn proc_sys_reset_clk_dac_0/peripheral_aresetn
    drop_intf [p145b_axis ssr_iq_split {m_q_axis M_Q_AXIS}]
    drop_intf rfdc/s00_axis
    if {[llength [get_bd_cells -quiet iq_q_cc]] == 0} {
        create_bd_cell -type ip -vlnv xilinx.com:ip:axis_clock_converter:1.1 iq_q_cc
    }
    set_property -dict [list \
        CONFIG.TDATA_NUM_BYTES {32} \
        CONFIG.IS_ACLK_ASYNC {1} \
        CONFIG.ACLK_RATIO {1:2} \
        CONFIG.SYNCHRONIZATION_STAGES {2} \
        CONFIG.HAS_TKEEP {0} \
        CONFIG.HAS_TLAST {0} \
        CONFIG.HAS_TSTRB {0} \
    ] [get_bd_cells iq_q_cc]
    foreach pin {iq_q_cc/s_axis_aclk iq_q_cc/s_axis_aresetn iq_q_cc/m_axis_aclk iq_q_cc/m_axis_aresetn} {
        foreach net [get_bd_nets -quiet -of_objects [get_bd_pins $pin]] {
            disconnect_bd_net $net [get_bd_pins $pin]
        }
    }
    connect_bd_intf_net [get_bd_intf_pins [p145b_axis ssr_iq_split {m_q_axis M_Q_AXIS}]] [get_bd_intf_pins iq_q_cc/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins iq_q_cc/M_AXIS] [get_bd_intf_pins rfdc/s00_axis]
    connect_bd_net [get_bd_pins rfdc/clk_dac2] [get_bd_pins iq_q_cc/s_axis_aclk]
    connect_bd_net [get_bd_pins proc_sys_reset_clk_dac_2/peripheral_aresetn] [get_bd_pins iq_q_cc/s_axis_aresetn]
    connect_bd_net [get_bd_pins rfdc/clk_dac0] [get_bd_pins iq_q_cc/m_axis_aclk]
    connect_bd_net [get_bd_pins proc_sys_reset_clk_dac_0/peripheral_aresetn] [get_bd_pins iq_q_cc/m_axis_aresetn]
    puts "IQ_Q_CC restored"
}

open_project $proj
open_bd_design [get_files rfsoc_ofdm.bd]
current_bd_design [get_bd_designs rfsoc_ofdm]

if {[catch {
    add_files -norecurse [file join $p145b_root hdl pl_ofdm_mod_video.v]
    set inc [get_property include_dirs [current_fileset]]
    lappend inc [file join $p145b_root hdl]
    set_property include_dirs $inc [current_fileset]
    update_compile_order -fileset sources_1

    install_one_fclk
    use_mod pl_ofdm_mod_video
    set_mts true
    install_pl_sysref
    add_files -fileset constrs_1 -norecurse [file join $p145b_root constraints pl_sysref_4x2.xdc]
    validate_bd_design
    save_bd_design
    regen_wrapper
    set wrap [get_files -quiet *rfsoc_ofdm_wrapper.vhd]
    set wrap_txt [read [open [lindex $wrap 0] r]]
    if {![string match *pl_sysref_clk_p* $wrap_txt]} {
        error "wrapper was not regenerated; pl_sysref_clk_p is missing"
    }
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
    catch {remove_pl_sysref}
    catch {restore_q_cc}
    catch {set_mts false}
    catch {use_mod pl_ofdm_mod}
    catch {validate_bd_design}
    catch {save_bd_design}
    catch {regen_wrapper}
    catch {close_project}
    exit 1
}

catch {remove_pl_sysref}
catch {restore_q_cc}
catch {set_mts false}
catch {use_mod pl_ofdm_mod}
catch {validate_bd_design}
catch {save_bd_design}
catch {regen_wrapper}
close_project
exit 0
