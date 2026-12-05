# The arm bit is a slow GPIO level sampled into the ADC clock.
# Only the first synchronizer flop is a clock-domain crossing.
set_false_path -to [get_pins -hier {*arm_sync_reg[0]/D}]
