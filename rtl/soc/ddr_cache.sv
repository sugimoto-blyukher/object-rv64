// Two ways, 128 sets and 32-byte lines. The CPU and page walker use the
// same data cache. All requests block until their refill or eviction completes.
module ddr_cache #(
    parameter logic WRITABLE = 1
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
    logic [127:0] valid0, valid1, dirty0, dirty1, older;
    (* ram_style = "block" *) logic [15:0] tag0 [0:127], tag1 [0:127];
    logic [15:0] tag0_data, tag1_data;
    logic [27:0] saved_addr;
    logic [63:0] saved_data;
    logic [7:0] saved_mask;
    logic saved_store;
    logic victim, maintenance;
    logic [7:0] scan;
    logic [1:0] beat;
    logic [63:0] way0_data, way1_data;
    wire [6:0] index = maintenance ? scan[6:0] : saved_addr[11:5];
    wire [15:0] victim_tag = victim ? tag1_data : tag0_data;
    wire match0 = valid0[index] && tag0_data == saved_addr[27:12];
    wire match1 = valid1[index] && tag1_data == saved_addr[27:12];
    wire replace_way = valid0[index] && (!valid1[index] || older[index]);
    wire need_writeback = replace_way ? valid1[index] && dirty1[index] :
                                       valid0[index] && dirty0[index];
    wire scan_dirty = scan[7] ? valid1[index] && dirty1[index] :
                               valid0[index] && dirty0[index];

    logic ram_read, ram_write, ram_way;
    logic [8:0] ram_index;
    logic [7:0] ram_mask;
    logic [63:0] ram_wdata;
    assign busy = phase != IDLE;
    assign mem_req = phase == EVICT_REQ || phase == REFILL_REQ;
    assign mem_write = phase == EVICT_REQ;
    assign mem_addr = mem_write ? {victim_tag,index,beat,3'b0} :
                                  {saved_addr[27:5],beat,3'b0};
    assign mem_wdata = victim ? way1_data : way0_data;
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
                ram_index = address[11:3];
            end
            LOOKUP: begin
                ram_write = WRITABLE && (match0 || match1) && saved_store;
                ram_way = match1;
                ram_index = saved_addr[11:3];
                ram_mask = saved_mask;
                ram_wdata = saved_data;
            end
            EVICT_READ: ram_read = 1;
            REFILL_WAIT: ram_write = mem_resp && !mem_err;
            RETRY: begin
                ram_read = 1;
                ram_index = saved_addr[11:3];
            end
            default: begin end
        endcase
    end

    wire tag_read = (phase == IDLE && request && !flush && !invalidate) ||
                    phase == RETRY || (phase == FLUSH_SCAN && scan_dirty);
    wire tag_write = phase == REFILL_WAIT && mem_resp && !mem_err && beat == 3;
    wire [6:0] tag_index = phase == IDLE ? address[11:5] : index;

    // Each way uses a synchronous tag port. Lookup reads tags alongside the
    // data, and a dirty flush reads its tags before entering EVICT_READ.
    always @(posedge clk) begin
        if (tag_write && !victim)
            tag0[tag_index] <= saved_addr[27:12];
        else if (tag_read)
            tag0_data <= tag0[tag_index];
        if (tag_write && victim)
            tag1[tag_index] <= saved_addr[27:12];
        else if (tag_read)
            tag1_data <= tag1[tag_index];
    end

    (* ram_style = "block" *) logic [63:0] way0 [0:511], way1 [0:511];
    always @(posedge clk) begin
        if (ram_read) begin
            way0_data <= way0[ram_index];
            way1_data <= way1[ram_index];
        end
        for (integer lane=0;lane<8;lane=lane+1) begin
            if (ram_write && !ram_way && ram_mask[lane])
                way0[ram_index][lane*8 +:8] <= ram_wdata[lane*8 +:8];
            if (ram_write && ram_way && ram_mask[lane])
                way1[ram_index][lane*8 +:8] <= ram_wdata[lane*8 +:8];
        end
    end

    always_ff @(posedge clk) begin
        response <= 0;
        flush_done <= 0;
        if (reset) begin
            phase <= IDLE;
            valid0 <= 0;
            valid1 <= 0;
            dirty0 <= 0;
            dirty1 <= 0;
            older <= 0;
            maintenance <= 0;
            error <= 0;
            flush_error <= 0;
        end else case (phase)
            IDLE: begin
                if (invalidate) begin
                    valid0 <= 0;
                    valid1 <= 0;
                    dirty0 <= 0;
                    dirty1 <= 0;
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
            LOOKUP: if (match0 || match1) begin
                older[index] <= match0;
                if (WRITABLE && saved_store) begin
                    if (match1) dirty1[index] <= 1;
                    else dirty0[index] <= 1;
                end
                data <= match1 ? way1_data : way0_data;
                response <= 1;
                phase <= IDLE;
            end else begin
                victim <= replace_way;
                beat <= 0;
                if (WRITABLE && need_writeback) phase <= EVICT_READ;
                else begin
                    if (replace_way) valid1[index] <= 0;
                    else valid0[index] <= 0;
                    phase <= REFILL_REQ;
                end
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
                    if (victim) dirty1[index] <= 0;
                    else dirty0[index] <= 0;
                    beat <= 0;
                    if (maintenance) begin
                        scan <= scan + 1'b1;
                        phase <= (&scan) ? FLUSH_FINISH : FLUSH_SCAN;
                    end else begin
                        if (victim) valid1[index] <= 0;
                        else valid0[index] <= 0;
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
                    if (victim) begin
                        valid1[index] <= 1;
                        dirty1[index] <= 0;
                    end else begin
                        valid0[index] <= 1;
                        dirty0[index] <= 0;
                    end
                    phase <= RETRY;
                end else begin
                    beat <= beat + 1'b1;
                    phase <= REFILL_REQ;
                end
            end
            RETRY: phase <= LOOKUP;
            FLUSH_SCAN: if (scan_dirty) begin
                beat <= 0;
                victim <= scan[7];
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
