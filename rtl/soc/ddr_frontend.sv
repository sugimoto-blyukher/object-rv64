module ddr_frontend #(
    parameter integer ICACHE_SETS = 128,
    parameter integer ICACHE_WAYS = 1,
    parameter integer DCACHE_SETS = 128,
    parameter integer DCACHE_WAYS = 1
) (
    input logic clk, reset, discard,
    input logic halt, idle_core, fence,
    output logic fence_done, fence_error, quiescent,
    input logic request, fetch, write_valid,
    input logic [27:0] addr,
    input logic [63:0] wdata,
    input logic [7:0] mask,
    output logic response, error,
    output logic [63:0] data,
    output logic mem_req, mem_write,
    output logic [27:0] mem_addr,
    output logic [63:0] mem_wdata,
    output logic [7:0] mem_mask,
    input logic mem_resp, mem_err,
    input logic [63:0] mem_data
);
    logic i_busy, d_busy, i_resp, d_resp, i_err, d_err;
    logic [63:0] i_data, d_data;
    logic i_req, d_req, d_write;
    logic [27:0] i_addr, d_addr;
    logic [63:0] d_wdata;
    logic [7:0] d_mask;
    logic flush_sent, halt_passed, flush_done, flush_error, is_fence;
    logic instruction_mem;
    wire flush_start = !flush_sent && !d_busy && !i_busy && !discard &&
                       (fence || (halt && idle_core && !halt_passed));
    wire invalidate_i = discard || (flush_done && !flush_error);
    assign quiescent = !i_busy && !d_busy && !flush_sent &&
                       (!halt || halt_passed || discard);
    assign fence_done = flush_done && is_fence;
    assign fence_error = flush_error;
    assign response = i_resp || d_resp;
    assign error = i_resp ? i_err : d_err;
    assign data = i_resp ? i_data : d_data;
    assign mem_req = i_req || d_req;
    assign mem_write = d_req && d_write;
    assign mem_addr = i_req ? i_addr : d_addr;
    assign mem_wdata = d_wdata;
    assign mem_mask = i_req ? 8'hff : d_mask;

    ddr_cache #(.WRITABLE(0),.SETS(ICACHE_SETS),.WAYS(ICACHE_WAYS)) instructions (
        .clk,.reset,.invalidate(invalidate_i),.request(request && fetch),.store(1'b0),
        .address(addr),.write_data(64'b0),.mask(8'b0),.busy(i_busy),
        .response(i_resp),.error(i_err),.data(i_data),.flush(1'b0),.flush_done(),.flush_error(),
        .mem_req(i_req),.mem_write(),.mem_addr(i_addr),.mem_wdata(),.mem_mask(),
        .mem_resp(mem_resp && instruction_mem),.mem_err,.mem_data
    );
    ddr_cache #(.SETS(DCACHE_SETS),.WAYS(DCACHE_WAYS)) data_cache (
        .clk,.reset,.invalidate(discard),.request(request && !fetch),.store(write_valid),
        .address(addr),.write_data(wdata),.mask,.busy(d_busy),.response(d_resp),.error(d_err),
        .data(d_data),.flush(flush_start),.flush_done,.flush_error,
        .mem_req(d_req),.mem_write(d_write),.mem_addr(d_addr),.mem_wdata(d_wdata),.mem_mask(d_mask),
        .mem_resp(mem_resp && !instruction_mem),.mem_err,.mem_data
    );
    always_ff @(posedge clk) begin
        if (reset) begin
            flush_sent <= 0;
            halt_passed <= 0;
            is_fence <= 0;
            instruction_mem <= 0;
        end else begin
            if (i_req || d_req) instruction_mem <= i_req;
            if (!halt || discard) halt_passed <= 0;
            if (flush_start) begin
                flush_sent <= 1;
                is_fence <= fence;
            end
            if (flush_done) begin
                flush_sent <= 0;
                if (!is_fence && !flush_error) halt_passed <= 1;
            end
        end
    end
    `ifndef SYNTHESIS
    always_ff @(posedge clk) if (!reset) assert (!(i_req && d_req));
    `endif
endmodule
