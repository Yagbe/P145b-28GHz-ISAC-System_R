# Second RFSoC (receiver), RD_EQ receiver with a fine range map.
# Same video path. 8x2048 range-Doppler map with every delay sample, about 17 cm
# per column. HDL version 0x15AE0009. Writes bitstream/p145b_wideband_iq_rx_isac_RD_FINE.bit.

set script_dir [file normalize [file dirname [info script]]]
set origin     [file normalize [file join $script_dir ..]]
set proj_dir   [file join $origin vivado_rfsoc4x2_rx_isac_rd_fine]
set bit_dir    [file join $origin bitstream]
set log_dir    [file join $origin build_logs isac_rd_fine]
set bit_out    [file join $bit_dir p145b_wideband_iq_rx_isac_RD_FINE.bit]
set hwh_out    [file join $bit_dir p145b_wideband_iq_rx_isac_RD_FINE.hwh]
set rate_out   [file join $bit_dir p145b_wideband_iq_rx_isac_RD_FINE_fs.txt]

foreach forbidden {p145b_wideband_iq_rx_isac_SOFT.bit p145b_wideband_iq_rx_isac_RD.bit p145b_wideband_iq_rx_isac_RD_EQ.bit p145b_wideband_tx.bit p145b_wideband_iq.bit p145b_wideband_iq_shift.bit p145b_wideband_iq_rx.bit p145b_wideband_iq_rx_sense.bit p145b_wideband_iq_rx_isac.bit p145b_wideband_iq_rx_isac_FINAL.bit p145b_wideband_iq_rx_multiframe.bit p145b_wideband_iq_pl_mod.bit p145b_wideband_iq_pl_mod_video.bit p145b_wideband_iq_pl_mod_video_onefclk.bit p145b_wideband_iq_pl_mod_video_onefclk_plsys.bit} {
    if {[file tail $bit_out] eq $forbidden} {
        puts "BUILD_STOPPED refusing to overwrite $forbidden"
        exit 1
    }
}
if {[llength [get_projects -quiet]]} {
    puts "BUILD_STOPPED close the open Vivado project first"
    exit 1
}

proc die {msg} {
    puts "BUILD_STOPPED $msg"
    exit 1
}

puts "STEP create_project"
file mkdir $bit_dir
file mkdir $log_dir
create_project p145b_wideband_iq_rx_isac_rd_fine $proj_dir -part xczu48dr-ffvg1517-2-e -force
set_property board_part_repo_paths {C:/Users/ghali/Downloads/P145b/vivado-board-files/RFSoC4x2-BSP-master/board_files} [current_project]
set_property board_part realdigital.org:rfsoc4x2:part0:1.0 [current_project]
set_property target_language Verilog [current_project]
set_property source_mgmt_mode All [current_project]

add_files -norecurse [list \
    [file join $origin hdl axis_capture.v] \
    [file join $origin hdl axis_tap.v] \
    [file join $origin hdl iq_capture_core.v] \
    [file join $origin hdl fft2048.v] \
    [file join $origin hdl pl_ofdm_isac_rd_fine.v] \
]
set_property include_dirs [list [file join $origin hdl]] [current_fileset]
add_files -norecurse [list \
    [file join $origin hdl isac_train.vh] \
    [file join $origin hdl isac_tables.vh] \
    [file join $origin hdl cos_q15_1024.vh] \
    [file join $origin hdl fft_twiddles.vh] \
]
set_property file_type {Verilog Header} [get_files {isac_train.vh isac_tables.vh cos_q15_1024.vh fft_twiddles.vh}]
add_files -fileset constrs_1 -norecurse [list \
    [file join $origin constraints rx_cdc.xdc] \
    [file join $origin constraints isac_cdc.xdc] \
]
update_compile_order -fileset sources_1

create_bd_design rfsoc_rx
current_bd_design rfsoc_rx

puts "STEP zynq"
set zynq [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e:3.5 zynq_ultra_ps_e]
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1"} $zynq
set_property -dict [list \
    CONFIG.PSU__USE__M_AXI_GP0 {1} \
    CONFIG.PSU__USE__M_AXI_GP1 {0} \
    CONFIG.PSU__USE__S_AXI_GP2 {1} \
    CONFIG.PSU__USE__S_AXI_GP3 {1} \
    CONFIG.PSU__USE__IRQ0 {1} \
    CONFIG.PSU__FPGA_PL0_ENABLE {1} \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100} \
    CONFIG.PSU__SAXIGP2__DATA_WIDTH {128} \
    CONFIG.PSU__SAXIGP3__DATA_WIDTH {128} \
] $zynq

puts "STEP rfdc"
set rfdc [create_bd_cell -type ip -vlnv xilinx.com:ip:usp_rf_data_converter:2.6 rfdc]

proc disable_unused_slices {} {
    foreach tile {0 1 2 3} {
        foreach blk {0 1 2 3} {
            set id "${tile}${blk}"
            catch {set_property CONFIG.DAC_Slice${id}_Enable {false} [get_bd_cells rfdc]}
            if {$id ne "20" && $id ne "22"} {
                catch {set_property CONFIG.ADC_Slice${id}_Enable {false} [get_bd_cells rfdc]}
            }
        }
    }
}

# Fabric clock on this part only goes to 240 MHz, and the AXI word is at most
# 12 samples, so 3.84 GS/s real cannot cross into the PL in one piece.
# Decimation 2, 8 samples/clock: 1.92 GS/s real, Nyquist 960 MHz.
# Coarse mixer frequency 3 means 0 Hz (no shift). Mixer type 1 is Coarse.
proc apply_adc_config {} {
    disable_unused_slices
    set_property -dict [list \
        CONFIG.ADC2_PLL_Enable {true} \
        CONFIG.ADC2_Refclk_Freq {384.000} \
        CONFIG.ADC2_Sampling_Rate {3.840} \
        CONFIG.ADC2_Outclk_Freq {240.000} \
        CONFIG.ADC_Slice20_Enable {true} \
        CONFIG.ADC_Slice22_Enable {true} \
        CONFIG.ADC_Data_Type20 {0} \
        CONFIG.ADC_Data_Type22 {0} \
        CONFIG.ADC_Decimation_Mode20 {2} \
        CONFIG.ADC_Decimation_Mode22 {2} \
        CONFIG.ADC_Data_Width20 {8} \
        CONFIG.ADC_Data_Width22 {8} \
        CONFIG.ADC_Mixer_Type20 {1} \
        CONFIG.ADC_Mixer_Type22 {1} \
    ] [get_bd_cells rfdc]
    set_property -dict [list \
        CONFIG.ADC_Coarse_Mixer_Freq20 {3} \
        CONFIG.ADC_Coarse_Mixer_Freq22 {3} \
    ] [get_bd_cells rfdc]
}

if {[catch {apply_adc_config} cfg_err]} {
    die "RFDC config failed: $cfg_err"
}
set capture_fs 1920000000
puts "CAPTURE_FS $capture_fs"
set fh [open $rate_out w]
puts $fh $capture_fs
close $fh

puts "STEP clocks_resets"
set rst_ps [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_ps]
set rst_adc [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_adc]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] [get_bd_pins rst_ps/slowest_sync_clk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_resetn0] [get_bd_pins rst_ps/ext_reset_in]
connect_bd_net [get_bd_pins rfdc/clk_adc2] [get_bd_pins rst_adc/slowest_sync_clk] [get_bd_pins rfdc/m2_axis_aclk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_resetn0] [get_bd_pins rst_adc/ext_reset_in]
connect_bd_net [get_bd_pins rst_adc/peripheral_aresetn] [get_bd_pins rfdc/m2_axis_aresetn]

puts "STEP capture_channels"
# 4096 beats * 8 samples = 32768 int16. One OFDM frame is 20480 samples.
# The FIFO is 8192 beats deep, so a 4096-beat capture never fills it and the
# ADC stream stays contiguous.
set BEATS 4096

proc build_channel {suffix rfdc_axis hp_intf hp_aclk} {
    global BEATS
    set tap  [create_bd_cell -type module -reference axis_tap tap_${suffix}]
    set cap  [create_bd_cell -type module -reference axis_capture cap_${suffix}]
    set_property -dict [list CONFIG.DATA_BITS {128} CONFIG.BEATS $BEATS] $cap
    set fifo [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo:2.0 fifo_${suffix}]
    set_property -dict [list \
        CONFIG.FIFO_DEPTH {8192} \
        CONFIG.HAS_TLAST {1} \
        CONFIG.TDATA_NUM_BYTES {16} \
        CONFIG.IS_ACLK_ASYNC {1} \
        CONFIG.FIFO_MEMORY_TYPE {block} \
    ] $fifo
    set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 dma_${suffix}]
    set_property -dict [list \
        CONFIG.c_include_sg {0} \
        CONFIG.c_include_mm2s {0} \
        CONFIG.c_include_s2mm {1} \
        CONFIG.c_s_axis_s2mm_tdata_width {128} \
        CONFIG.c_m_axi_s2mm_data_width {128} \
        CONFIG.c_addr_width {64} \
        CONFIG.c_s2mm_burst_size {16} \
        CONFIG.c_sg_length_width {26} \
    ] $dma

    connect_bd_intf_net [get_bd_intf_pins rfdc/${rfdc_axis}] [get_bd_intf_pins tap_${suffix}/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins tap_${suffix}/M0_AXIS] [get_bd_intf_pins cap_${suffix}/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins cap_${suffix}/M_AXIS] [get_bd_intf_pins fifo_${suffix}/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins fifo_${suffix}/M_AXIS] [get_bd_intf_pins dma_${suffix}/S_AXIS_S2MM]
    connect_bd_intf_net [get_bd_intf_pins dma_${suffix}/M_AXI_S2MM] [get_bd_intf_pins zynq_ultra_ps_e/${hp_intf}]

    connect_bd_net [get_bd_pins rfdc/clk_adc2] [get_bd_pins tap_${suffix}/aclk] [get_bd_pins cap_${suffix}/aclk] [get_bd_pins fifo_${suffix}/s_axis_aclk]
    connect_bd_net [get_bd_pins rst_adc/peripheral_aresetn] [get_bd_pins cap_${suffix}/aresetn] [get_bd_pins fifo_${suffix}/s_axis_aresetn]
    connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] \
        [get_bd_pins fifo_${suffix}/m_axis_aclk] \
        [get_bd_pins dma_${suffix}/s_axis_s2mm_aclk] \
        [get_bd_pins dma_${suffix}/m_axi_s2mm_aclk] \
        [get_bd_pins dma_${suffix}/s_axi_lite_aclk] \
        [get_bd_pins zynq_ultra_ps_e/${hp_aclk}]
    connect_bd_net [get_bd_pins rst_ps/peripheral_aresetn] \
        [get_bd_pins fifo_${suffix}/m_axis_aresetn] \
        [get_bd_pins dma_${suffix}/axi_resetn]
}

# ADC A, silkscreen jack A, vin2_23, tile 2 block 1 -> I
# ADC B, silkscreen jack B, vin2_01, tile 2 block 0 -> Q
if {[llength [get_bd_intf_pins -quiet rfdc/m22_axis]] == 0 || [llength [get_bd_intf_pins -quiet rfdc/m20_axis]] == 0} {
    puts "RFDC_AXIS_PINS [get_bd_intf_pins rfdc/*axis*]"
    die "expected rfdc/m22_axis and rfdc/m20_axis"
}
build_channel i m22_axis S_AXI_HP0_FPD saxihp0_fpd_aclk
build_channel q m20_axis S_AXI_HP1_FPD saxihp1_fpd_aclk

puts "STEP gpio_irq_axi"
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 capture_gpio]
set_property -dict [list \
    CONFIG.C_GPIO_WIDTH {1} \
    CONFIG.C_ALL_OUTPUTS {1} \
    CONFIG.C_DOUT_DEFAULT {0x00000000} \
] $gpio
connect_bd_net [get_bd_pins capture_gpio/gpio_io_o] [get_bd_pins cap_i/arm] [get_bd_pins cap_q/arm]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] [get_bd_pins capture_gpio/s_axi_aclk]
connect_bd_net [get_bd_pins rst_ps/peripheral_aresetn] [get_bd_pins capture_gpio/s_axi_aresetn]

set irq_concat [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 irq_concat]
set_property CONFIG.NUM_PORTS {2} $irq_concat
connect_bd_net [get_bd_pins dma_i/s2mm_introut] [get_bd_pins irq_concat/In0]
connect_bd_net [get_bd_pins dma_q/s2mm_introut] [get_bd_pins irq_concat/In1]

set axi_intc [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_intc:4.1 axi_intc]
connect_bd_net [get_bd_pins irq_concat/dout] [get_bd_pins axi_intc/intr]
connect_bd_net [get_bd_pins axi_intc/irq] [get_bd_pins zynq_ultra_ps_e/pl_ps_irq0]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] [get_bd_pins axi_intc/s_axi_aclk]
connect_bd_net [get_bd_pins rst_ps/peripheral_aresetn] [get_bd_pins axi_intc/s_axi_aresetn]

set lite [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_lite]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {6}] $lite
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e/M_AXI_HPM0_FPD] [get_bd_intf_pins axi_lite/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M00_AXI] [get_bd_intf_pins rfdc/s_axi]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M01_AXI] [get_bd_intf_pins dma_i/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M02_AXI] [get_bd_intf_pins dma_q/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M03_AXI] [get_bd_intf_pins capture_gpio/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M04_AXI] [get_bd_intf_pins axi_intc/s_axi]

puts "STEP isac"
set isac [create_bd_cell -type module -reference pl_ofdm_isac_rd_fine pl_isac]
connect_bd_intf_net [get_bd_intf_pins tap_i/M1_AXIS] [get_bd_intf_pins pl_isac/I_AXIS]
connect_bd_intf_net [get_bd_intf_pins tap_q/M1_AXIS] [get_bd_intf_pins pl_isac/Q_AXIS]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M05_AXI] [get_bd_intf_pins pl_isac/S_AXI]
connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] [get_bd_pins pl_isac/pl_clk]
connect_bd_net [get_bd_pins rst_ps/peripheral_aresetn] [get_bd_pins pl_isac/pl_resetn]
connect_bd_net [get_bd_pins rfdc/clk_adc2] [get_bd_pins pl_isac/adc_clk]
connect_bd_net [get_bd_pins rst_adc/peripheral_aresetn] [get_bd_pins pl_isac/adc_resetn]
connect_bd_net [get_bd_pins capture_gpio/gpio_io_o] [get_bd_pins pl_isac/arm]

connect_bd_net [get_bd_pins zynq_ultra_ps_e/pl_clk0] \
    [get_bd_pins axi_lite/aclk] \
    [get_bd_pins zynq_ultra_ps_e/maxihpm0_fpd_aclk] \
    [get_bd_pins rfdc/s_axi_aclk]
connect_bd_net [get_bd_pins rst_ps/peripheral_aresetn] [get_bd_pins axi_lite/aresetn] [get_bd_pins rfdc/s_axi_aresetn]

puts "STEP external_analog"
foreach pin {adc2_clk sysref_in} {
    if {[llength [get_bd_intf_pins -quiet rfdc/$pin]] == 0} {
        die "missing rfdc/$pin"
    }
    make_bd_intf_pins_external [get_bd_intf_pins rfdc/$pin]
}
set vins [get_bd_intf_pins -quiet rfdc/vin*]
puts "RFDC_VIN $vins"
if {[llength $vins] < 2} {
    die "expected vin ports for ADC A and ADC B, got: $vins"
}
foreach pin $vins {
    make_bd_intf_pins_external $pin
}
set vouts [get_bd_intf_pins -quiet rfdc/vout*]
if {[llength $vouts]} {
    die "DAC outputs are still enabled: $vouts"
}
set adc_clk_port [get_bd_intf_ports -quiet adc2_clk*]
if {[llength $adc_clk_port]} {
    set_property CONFIG.FREQ_HZ {384000000.0} [lindex $adc_clk_port 0]
}

puts "STEP address"
assign_bd_address
# Registers 0x0000, image 0x2000, profile 0x4000, difference 0x5000,
# baseline 0x6000, RD map 0x8000-0x17FFF (8x2048): window must be 128K.
set isac_seg [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces zynq_ultra_ps_e/Data] -filter {NAME =~ *pl_isac*}]
if {[llength $isac_seg] != 1} {
    die "pl_isac address segment not found: $isac_seg"
}
set_property range 128K $isac_seg
puts "ISAC_ADDR [get_property offset $isac_seg] RANGE [get_property range $isac_seg]"
foreach seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces zynq_ultra_ps_e/Data]] {
    puts "ADDR_SEG [get_property name $seg] [get_property offset $seg] [get_property range $seg]"
}
save_bd_design

puts "STEP validate"
if {[catch {validate_bd_design} verr]} {
    die "validate_bd_design: $verr"
}
puts "BD_VALIDATE_OK"

set wrapper [make_wrapper -files [get_files rfsoc_rx.bd] -top -force]
add_files -norecurse $wrapper
set_property top rfsoc_rx_wrapper [current_fileset]
update_compile_order -fileset sources_1
save_bd_design

puts "STEP impl"
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set impl_status [get_property STATUS [get_runs impl_1]]
set impl_wns [get_property STATS.WNS [get_runs impl_1]]
puts "IMPL_STATUS $impl_status"
puts "IMPL_WNS $impl_wns"
if {$impl_status ne "write_bitstream Complete!"} {
    die "implementation status: $impl_status"
}
set impl_whs [get_property STATS.WHS [get_runs impl_1]]
puts "IMPL_WHS $impl_whs"
if {$impl_wns < 0 || $impl_whs < 0} {
    die "timing not met, WNS $impl_wns WHS $impl_whs"
}

puts "STEP reports"
if {[catch {
    open_run impl_1
    report_timing_summary -max_paths 20 -file [file join $log_dir timing_summary.rpt]
    report_clock_interaction -file [file join $log_dir clock_interaction.rpt]
    report_cdc -details -file [file join $log_dir cdc.rpt]
    report_utilization -file [file join $log_dir utilization.rpt]
    report_utilization -hierarchical -file [file join $log_dir utilization_hier.rpt]
    report_methodology -file [file join $log_dir methodology.rpt]
    report_drc -file [file join $log_dir drc.rpt]
    puts "LATCHES [llength [all_latches]]"
    puts "ISAC_CELLS [llength [get_cells -hier -quiet -filter {NAME =~ *pl_isac*}]]"
    puts "ISAC_FFT_CELLS [llength [get_cells -hier -quiet -filter {NAME =~ *pl_isac*u_fft*}]]"
} rep_err]} {
    puts "REPORT_WARNING $rep_err"
}

set built_bit [glob -nocomplain [file join $proj_dir p145b_wideband_iq_rx_isac_rd_fine.runs impl_1 *.bit]]
if {$built_bit eq ""} {
    die "bitstream file missing"
}
file copy -force [lindex $built_bit 0] $bit_out

set built_hwh [glob -nocomplain [file join $proj_dir p145b_wideband_iq_rx_isac_rd_fine.gen sources_1 bd rfsoc_rx hw_handoff *.hwh]]
if {$built_hwh eq ""} {
    die "hwh file missing"
}
file copy -force [lindex $built_hwh 0] $hwh_out
puts "BITSTREAM_DONE $bit_out"
exit 0
