module uart_loopback(input wire clk, uart_rx, output wire uart_tx);
    reg [7:0] reset_shift = '1;
    always @(posedge clk) reset_shift <= {reset_shift[6:0],1'b0};
    wire rx_valid, tx_ready;
    wire [7:0] rx_data;
    uart_phy link (
        .clk,.reset(reset_shift[7]),.rx(uart_rx),.tx(uart_tx),.rx_valid,.rx_error(),
        .rx_data,.tx_valid(rx_valid),.tx_ready,.tx_data(rx_data)
    );
endmodule
