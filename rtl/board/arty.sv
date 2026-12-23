module arty #(
    parameter integer CLOCK_HZ = 100000000,
    parameter integer BAUD = 1000000,
    parameter logic FETCH_REUSE = 1,
    parameter logic REGISTER_WRITEBACK = 0
) (
    input logic clk, uart_rx,
    output logic uart_tx
);
    logic [7:0] reset_shift = '1;
    always_ff @(posedge clk) reset_shift <= {reset_shift[6:0],1'b0};
    wire reset = reset_shift[7];
    wire rx_valid, rx_error, tx_valid, tx_ready;
    wire [7:0] rx_data, tx_data;
    uart_phy #(.CLOCK_HZ(CLOCK_HZ),.BAUD(BAUD)) transport (
        .clk,.reset,.rx(uart_rx),.tx(uart_tx),
        .rx_valid,.rx_error,.rx_data,.tx_valid,.tx_ready,.tx_data
    );
    soc #(.CLOCK_HZ(CLOCK_HZ),.FETCH_REUSE(FETCH_REUSE),.REGISTER_WRITEBACK(REGISTER_WRITEBACK)) system_on_chip (
        .clk,.reset,.rx_valid,.rx_error,.rx_data,.tx_ready,.tx_valid,.tx_data,
         .ddr_ready(1'b0),.ddr_response(1'b0),.ddr_error(1'b0),.ddr_rdata(64'b0),
        .ddr_request(),.ddr_write(),.ddr_address(),.ddr_wdata(),.ddr_mask(),
        .trace_valid(),.trace_trap(),.trace_pc(),.trace_data(),.trace_insn(),.trace_rd(),
        .trace_privilege(),.trace_memory(),.trace_address(),.trace_store_data(),.trace_mask()
    );
endmodule
