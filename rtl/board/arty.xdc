set_property -dict {PACKAGE_PIN R2 IOSTANDARD SSTL135} [get_ports clk]
set_property -dict {PACKAGE_PIN V12 IOSTANDARD LVCMOS33} [get_ports uart_rx]
set_property -dict {PACKAGE_PIN R12 IOSTANDARD LVCMOS33} [get_ports uart_tx]
create_clock -period 10.000 [get_ports clk]
