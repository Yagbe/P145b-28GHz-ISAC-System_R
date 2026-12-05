# LMK04828 SYSREF into the FPGA (RFSoC 4x2, HP bank 66).
# The analog SYSREF goes to the RFDC sysref_in pair; MTS also uses this PL copy.
set_property PACKAGE_PIN AP18 [get_ports pl_sysref_clk_p]
set_property PACKAGE_PIN AR18 [get_ports pl_sysref_clk_n]
set_property IOSTANDARD LVDS [get_ports pl_sysref_clk_p]
set_property IOSTANDARD LVDS [get_ports pl_sysref_clk_n]
set_property DIFF_TERM_ADV TERM_100 [get_ports pl_sysref_clk_p]
# 7.68 MHz. Keep it out of the data-clock timing paths.
create_clock -period 130.208 -name pl_sysref [get_ports pl_sysref_clk_p]
set_clock_groups -asynchronous -group [get_clocks pl_sysref]
