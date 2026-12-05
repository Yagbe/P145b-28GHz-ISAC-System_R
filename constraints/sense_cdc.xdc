# Capture request and capture-done cross between the ADC clock and pl_clk0.
set_false_path -to [get_pins -hier {*req_sync_reg[0]/D}]
set_false_path -to [get_pins -hier {*done_sync_reg[0]/D}]
set_false_path -to [get_pins -hier {*force_sync_reg[0]/D}]
