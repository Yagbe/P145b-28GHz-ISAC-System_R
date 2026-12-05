# Out-of-context synthesis of pl_ofdm_isac_rx only (no bitstream). Reports
# latches, resources and an estimate of timing at 100 MHz (pl_clk) and
# 240 MHz (adc_clk) before the full block-design build.
#   vivado -mode batch -source tcl/ooc_isac_rx.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file join $root build_logs ooc_isac_rx]
file mkdir $out
read_verilog [list \
    [file join $root hdl iq_capture_core.v] \
    [file join $root hdl fft2048.v] \
    [file join $root hdl pl_ofdm_isac_rx.v]]
synth_design -top pl_ofdm_isac_rx -part xczu48dr-ffvg1517-2-e -mode out_of_context \
    -include_dirs [list [file join $root hdl]]
create_clock -name pl_clk -period 10.000 [get_ports pl_clk]
create_clock -name adc_clk -period 4.167 [get_ports adc_clk]
set_clock_groups -asynchronous -group pl_clk -group adc_clk
report_utilization -file [file join $out utilization.rpt]
report_timing_summary -max_paths 20 -file [file join $out timing.rpt]
report_methodology -file [file join $out methodology.rpt]
report_drc -file [file join $out drc.rpt]
set latches [all_latches]
puts "OOC_LATCHES [llength $latches]"
puts "OOC_WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]"
puts "OOC_DONE"
