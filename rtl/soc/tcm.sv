module tcm #(
    parameter integer BYTES = 128 * 1024,
    localparam integer ADDR_BITS = $clog2(BYTES)
) (
    input logic clk,
    input logic req_a,
    input logic [ADDR_BITS-4:0] addr_a,
    input logic [63:0] write_a,
    input logic [7:0] mask_a,
    output wire [63:0] read_a,
    input logic req_b, store_b,
    input logic [ADDR_BITS-1:0] addr_b,
    input logic [7:0] write_b,
    output logic [7:0] read_b
);
    logic [2:0] lane_b;
    wire [63:0] host_word;
    always_ff @(posedge clk) if (req_b) lane_b <= addr_b[2:0];
    assign read_b = host_word[{lane_b,3'b0} +: 8];
    for (genvar lane=0; lane<8; lane=lane+1) begin: byte_lane
        (* ram_style = "block" *) logic [7:0] bytes [0:BYTES/8-1];
        logic [7:0] data_a, data_b;
        always @(posedge clk) begin
            if (req_a) begin
                if (mask_a[lane]) bytes[addr_a] <= write_a[lane*8 +: 8];
                else data_a <= bytes[addr_a];
            end
            if (req_b && addr_b[2:0] == 3'(lane)) begin
                if (store_b) bytes[addr_b[ADDR_BITS-1:3]] <= write_b;
                else data_b <= bytes[addr_b[ADDR_BITS-1:3]];
            end
        end
        assign read_a[lane*8 +: 8] = data_a;
        assign host_word[lane*8 +: 8] = data_b;
    end
endmodule
