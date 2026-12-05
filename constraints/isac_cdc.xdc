# iq_capture_core: request and done toggles cross between the ADC clock and
# pl_clk0. Only the first synchronizer flop is a crossing.
set_false_path -to [get_pins -hier -filter {NAME =~ *u_cap/req_sync_reg[0]/D}]
set_false_path -to [get_pins -hier -filter {NAME =~ *u_cap/done_sync_reg[0]/D}]
# The ADC-side status snapshot is held stable from the done toggle until the
# next request, so pl_clk0 samples it only after it has settled.
set_max_delay -datapath_only 4.0 -from [get_cells -hier -filter {NAME =~ *u_cap/a_*_reg*}]
