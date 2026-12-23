set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS33} [get_ports i_clk12]
create_clock -period 83.333 [get_ports i_clk12]
