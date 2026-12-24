// 32-byte lines. The CPU and page walker share the data cache.
// All requests block until their refill or eviction completes.
module ddr_cache #(
    parameter logic WRITABLE = 1,
    parameter integer SETS = 128,
    parameter integer WAYS = 1
) (
    input logic clk, reset, invalidate,
    input logic request, store,
    input logic [27:0] address,
    input logic [63:0] write_data,
    input logic [7:0] mask,
    output logic busy, response, error,
    output logic [63:0] data,
    input logic flush,
    output logic flush_done, flush_error,
    output logic mem_req, mem_write,
    output logic [27:0] mem_addr,
    output logic [63:0] mem_wdata,
    output logic [7:0] mem_mask,
    input logic mem_resp, mem_err,
    input logic [63:0] mem_data
);
    typedef enum logic [3:0] {
        IDLE, LOOKUP, EVICT_READ, EVICT_REQ, EVICT_WAIT,
        REFILL_REQ, REFILL_WAIT, RETRY, FLUSH_SCAN, FLUSH_FINISH
    } phase_t;
    phase_t phase;
    localparam integer OFFSET_BITS = 5;
    localparam integer SET_BITS = $clog2(SETS);
    localparam integer TAG_LOW = SET_BITS + OFFSET_BITS;
    localparam integer TAG_BITS = 28 - TAG_LOW;
    localparam integer SCAN_BITS = SET_BITS + (WAYS == 2 ? 1 : 0);

    if (SETS < 2 || SETS > 1024 || (SETS & (SETS - 1)) != 0 ||
        (WAYS != 1 && WAYS != 2)) begin: invalid_geometry
        initial $fatal(1, "cache requires 2 to 1024 power-of-two sets and 1 or 2 ways");
    end

    logic [27:0] saved_addr;
    logic [63:0] saved_data;
    logic [7:0] saved_mask;
    logic saved_store, maintenance;
    logic [SCAN_BITS-1:0] scan;
    logic [1:0] beat;
    wire [SET_BITS-1:0] index = maintenance ? scan[SET_BITS-1:0] :
                                             saved_addr[TAG_LOW-1:OFFSET_BITS];
    wire [WAYS-1:0] line_valid, line_dirty, hit;
    wire [TAG_BITS-1:0] tags [0:WAYS-1];
    wire [63:0] way_data [0:WAYS-1];
    wire miss = !(|hit);
    wire write_hit = WRITABLE && !miss && saved_store;
    wire scan_way, hit_way, replace_way, victim;
    wire [TAG_BITS-1:0] victim_tag;
    wire [63:0] hit_data;

    if (WAYS == 2) begin: two_ways
        logic [SETS-1:0] older;
        logic saved_victim;
        assign scan_way = scan[SCAN_BITS-1];
        assign hit_way = hit[1];
        assign replace_way = line_valid[0] && (!line_valid[1] || older[index]);
        assign victim = saved_victim;
        assign victim_tag = victim ? tags[1] : tags[0];
        assign hit_data = hit_way ? way_data[1] : way_data[0];
        assign mem_wdata = victim ? way_data[1] : way_data[0];

        always_ff @(posedge clk) begin
            if (reset) older <= 0;
            else if (phase == LOOKUP && !miss) older[index] <= hit[0];
            if (phase == LOOKUP && miss) saved_victim <= replace_way;
            else if (phase == FLUSH_SCAN) saved_victim <= scan_way;
        end
    end else begin: direct_mapped
        assign scan_way = 0;
        assign hit_way = 0;
        assign replace_way = 0;
        assign victim = 0;
        assign victim_tag = tags[0];
        assign hit_data = way_data[0];
        assign mem_wdata = way_data[0];
    end

    wire need_writeback = line_dirty[replace_way];
    wire scan_dirty = line_dirty[scan_way];
    logic ram_read, ram_write, ram_way;
    logic [SET_BITS+1:0] ram_index;
    logic [7:0] ram_mask;
    logic [63:0] ram_wdata;
    assign busy = phase != IDLE;
    assign mem_req = phase == EVICT_REQ || phase == REFILL_REQ;
    assign mem_write = phase == EVICT_REQ;
    assign mem_addr = mem_write ? {victim_tag,index,beat,3'b0} :
                                  {saved_addr[27:OFFSET_BITS],beat,3'b0};
    assign mem_mask = 8'hff;

    always_comb begin
        ram_read = 0;
        ram_write = 0;
        ram_way = victim;
        ram_index = {index,beat};
        ram_mask = 8'hff;
        ram_wdata = mem_data;
        case (phase)
            IDLE: begin
                ram_read = request && !flush;
                ram_index = address[TAG_LOW-1:3];
            end
            LOOKUP: begin
                ram_write = write_hit;
                ram_way = hit_way;
                ram_index = saved_addr[TAG_LOW-1:3];
                ram_mask = saved_mask;
                ram_wdata = saved_data;
            end
            EVICT_READ: ram_read = 1;
            REFILL_WAIT: ram_write = mem_resp && !mem_err;
            RETRY: begin
                ram_read = 1;
                ram_index = saved_addr[TAG_LOW-1:3];
            end
            default: begin end
        endcase
    end

    wire tag_read = (phase == IDLE && request && !flush && !invalidate) ||
                    phase == RETRY || (phase == FLUSH_SCAN && scan_dirty);
    wire tag_write = phase == REFILL_WAIT && mem_resp && !mem_err && beat == 3;
    wire [SET_BITS-1:0] tag_index = phase == IDLE ?
        address[TAG_LOW-1:OFFSET_BITS] : index;
    wire evict_done = phase == EVICT_WAIT && mem_resp && !mem_err && beat == 3;

    for (genvar way = 0; way < WAYS; way++) begin: cache_way
        logic [SETS-1:0] valid;
        // Keep the synchronous lookup, but use LUT RAM for the narrow tags.
        // The block RAM data input had stricter hold timing than this port.
        (* ram_style = "distributed" *) logic [TAG_BITS-1:0] tag_ram [0:SETS-1];
        (* ram_style = "block" *) logic [63:0] data_ram [0:SETS*4-1];
        logic [TAG_BITS-1:0] tag_data;
        logic [63:0] read_data;

        assign line_valid[way] = valid[index];
        assign hit[way] = line_valid[way] && tag_data == saved_addr[27:TAG_LOW];
        assign tags[way] = tag_data;
        assign way_data[way] = read_data;
        wire fill = tag_write && victim == (way != 0);
        wire drop = (phase == LOOKUP && miss && !need_writeback && replace_way == (way != 0)) ||
                    (evict_done && !maintenance && victim == (way != 0));

        always_ff @(posedge clk) begin
            if (reset || (phase == IDLE && invalidate)) valid <= 0;
            else if (fill) valid[index] <= 1;
            else if (drop) valid[index] <= 0;
        end

        if (WRITABLE) begin: dirty_state
            logic [SETS-1:0] dirty;
            assign line_dirty[way] = line_valid[way] && dirty[index];
            always_ff @(posedge clk) begin
                if (reset || (phase == IDLE && invalidate)) dirty <= 0;
                else if (phase == LOOKUP && write_hit && hit_way == (way != 0))
                    dirty[index] <= 1;
                else if (fill || (evict_done && victim == (way != 0)))
                    dirty[index] <= 0;
            end
        end else begin: read_only
            assign line_dirty[way] = 0;
        end

        always @(posedge clk) begin
            if (fill) tag_ram[tag_index] <= saved_addr[27:TAG_LOW];
            else if (tag_read) tag_data <= tag_ram[tag_index];
            if (ram_read) read_data <= data_ram[ram_index];
            for (integer lane = 0; lane < 8; lane++) begin
                if (ram_write && ram_way == (way != 0) && ram_mask[lane])
                    data_ram[ram_index][lane*8 +: 8] <= ram_wdata[lane*8 +: 8];
            end
        end
    end

    always_ff @(posedge clk) begin
        response <= 0;
        flush_done <= 0;
        if (reset) begin
            phase <= IDLE;
            maintenance <= 0;
            error <= 0;
            flush_error <= 0;
        end else case (phase)
            IDLE: begin
                if (invalidate) begin
                    // The per-way valid and dirty bits clear in this cycle.
                end else if (flush && WRITABLE) begin
                    maintenance <= 1;
                    scan <= 0;
                    flush_error <= 0;
                    phase <= FLUSH_SCAN;
                end else if (request) begin
                    saved_addr <= address;
                    saved_data <= write_data;
                    saved_mask <= mask;
                    saved_store <= store;
                    error <= 0;
                    phase <= LOOKUP;
                end
            end
            LOOKUP: if (!miss) begin
                data <= hit_data;
                response <= 1;
                phase <= IDLE;
            end else begin
                beat <= 0;
                phase <= need_writeback ? EVICT_READ : REFILL_REQ;
            end
            EVICT_READ: phase <= EVICT_REQ;
            EVICT_REQ: phase <= EVICT_WAIT;
            EVICT_WAIT: if (mem_resp) begin
                if (mem_err) begin
                    if (maintenance) begin
                        flush_error <= 1;
                        phase <= FLUSH_FINISH;
                    end else begin
                        error <= 1;
                        response <= 1;
                        phase <= IDLE;
                    end
                end else if (beat == 3) begin
                    beat <= 0;
                    if (maintenance) begin
                        scan <= scan + 1'b1;
                        phase <= (&scan) ? FLUSH_FINISH : FLUSH_SCAN;
                    end else begin
                        phase <= REFILL_REQ;
                    end
                end else begin
                    beat <= beat + 1'b1;
                    phase <= EVICT_READ;
                end
            end
            REFILL_REQ: phase <= REFILL_WAIT;
            REFILL_WAIT: if (mem_resp) begin
                if (mem_err) begin
                    error <= 1;
                    response <= 1;
                    phase <= IDLE;
                end else if (beat == 3) begin
                    phase <= RETRY;
                end else begin
                    beat <= beat + 1'b1;
                    phase <= REFILL_REQ;
                end
            end
            RETRY: phase <= LOOKUP;
            FLUSH_SCAN: if (scan_dirty) begin
                beat <= 0;
                phase <= EVICT_READ;
            end else if (&scan) phase <= FLUSH_FINISH;
            else scan <= scan + 1'b1;
            FLUSH_FINISH: begin
                maintenance <= 0;
                flush_done <= 1;
                phase <= IDLE;
            end
            default: phase <= IDLE;
        endcase
    end
endmodule
