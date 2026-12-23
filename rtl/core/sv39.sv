// Blocking translation and physical request. A single ordered memory path
// keeps PTE reads and A/D writes coherent with CPU stores.
module sv39 #(
    parameter integer TCM_BYTES = 128 * 1024,
    parameter logic HAS_DDR = 0
) (
    input logic clk, reset, flush,
    input logic request, fetch, write_req, read_req, atomic, check_only,
    input logic [63:0] addr, write_data,
    input logic [7:0] byte_mask,
    input logic [2:0] size,
    input logic [1:0] privilege_in,
    input logic [63:0] satp,
    input logic sum, mxr,
    input logic [63:0] pmp_cfg,
    input logic [239:0] pmp_entries,
    output logic response, access_fault, page_fault,
    output logic [63:0] data,

    output logic bus_req, bus_fetch, bus_write,
    output logic [63:0] bus_addr, bus_wdata,
    output logic [7:0] bus_mask,
    input logic bus_resp, bus_err,
    input logic [63:0] bus_data
);
    typedef enum logic [3:0] {
        IDLE, LOOKUP, WALK, WAIT_PTE, UPDATE, WAIT_UPDATE, ACCESS,
        WAIT_ACCESS, ACCESS_FAULT, PAGE_FAULT, CHECK_SUCCESS
    } phase_t;
    phase_t phase;
    logic [1:0] privilege;
    typedef struct packed {
        logic [26:0] vpn;
        logic [43:0] ppn;
        logic [1:0] level;
        logic [5:0] perm;
    } tlb_entry;
    tlb_entry itlb [0:7], dtlb [0:7], cached, candidate;
    logic [7:0] ivalid, dvalid;
    logic [2:0] ireplace, dreplace;
    logic hit;
    logic [63:0] va, req_data, pa, pte_addr, update_value;
    logic [7:0] req_mask;
    logic [2:0] req_size;
    logic req_fetch, req_write, req_read, req_atomic, req_check;
    wire wants_write = req_write || (req_atomic && req_read && (req_mask != 0));
    logic [1:0] walk_level;
    logic [43:0] table_ppn;
    logic permitted;
    wire walking = phase == WALK || phase == UPDATE;
    wire canonical = va[63:39] == {25{va[38]}};
    wire [26:0] vpn = va[38:12];
    wire [8:0] lookup_vpn = walk_level == 2 ? vpn[26:18] : walk_level == 1 ? vpn[17:9] : vpn[8:0];
    wire leaf = bus_data[1] || bus_data[3];
    wire invalid_pte = bus_data[63:54] != 0 || !bus_data[0] || (bus_data[2] && !bus_data[1]);
    localparam integer TCM_ADDR_BITS = $clog2(TCM_BYTES);
    function automatic logic is_ram(input [63:0] physical_address);
        is_ram = physical_address[63:TCM_ADDR_BITS] == (64'h20000000 >> TCM_ADDR_BITS) ||
                 (HAS_DDR && physical_address[63:28] == 8);
    endfunction
    wire table_location = is_ram(pte_addr);

    function automatic logic match_vpn(input tlb_entry item, input [26:0] target);
        case (item.level)
            2: match_vpn = item.vpn[26:18] == target[26:18];
            1: match_vpn = item.vpn[26:9] == target[26:9];
            default: match_vpn = item.vpn == target;
        endcase
    endfunction
    function automatic [63:0] physical(input [43:0] ppn, input [1:0] level,
                                         input [63:0] address);
        case (level)
            2: physical = {8'b0,ppn[43:18],address[29:0]};
            1: physical = {8'b0,ppn[43:9],address[20:0]};
            default: physical = {8'b0,ppn,address[11:0]};
        endcase
    endfunction
    function automatic logic permission(input [5:0] bits);
        // {D,A,U,X,W,R}
        permission = ((privilege == 0 && bits[3]) ||
                      (privilege == 1 && (!bits[3] || (!req_fetch && sum)))) &&
                     (!req_fetch || bits[2]) && (!wants_write || bits[1]) &&
                     (!req_read || bits[0] || (mxr && bits[2]));
    endfunction

    always_comb begin
        hit = 0;
        cached = '0;
        for (integer k=0;k<8;k=k+1) begin
            if (req_fetch && ivalid[k] && match_vpn(itlb[k],vpn)) begin
                hit = 1;
                cached = itlb[k];
            end
            if (!req_fetch && dvalid[k] && match_vpn(dtlb[k],vpn)) begin
                hit = 1;
                cached = dtlb[k];
            end
        end
    end
    assign bus_addr = walking ? pte_addr : pa;
    assign bus_fetch = !walking && req_fetch;
    assign bus_write = walking ? phase == UPDATE : req_write;
    assign bus_wdata = walking ? update_value : req_data;
    assign bus_mask = walking ? 8'hff : req_mask;
    wire atomic_target = is_ram(pa);
    assign bus_req = !reset && permitted &&
                     ((walking && table_location) ||
                      (phase == ACCESS && !req_check && (!req_atomic || atomic_target)));
    pmp protection (
        .cfg(pmp_cfg),.entries(pmp_entries),.address(bus_addr),
        .size(walking ? 3'd3 : req_size),.privilege(walking ? 2'd1 : privilege),
        .read_access(walking ? phase == WALK : req_read),
        .write_access(walking ? bus_write : wants_write),.execute_access(bus_fetch),.allowed(permitted)
    );
    assign response = phase == ACCESS_FAULT || phase == PAGE_FAULT || phase == CHECK_SUCCESS ||
                      (phase == WAIT_ACCESS && bus_resp);
    assign access_fault = phase == ACCESS_FAULT || (phase == WAIT_ACCESS && bus_err);
    assign page_fault = phase == PAGE_FAULT;
    assign data = bus_data;
    assign pte_addr = {8'b0,table_ppn,12'b0} | {52'b0,lookup_vpn,3'b0};

    task automatic cache_translation(input tlb_entry entry);
        begin
            if (req_fetch) begin
                itlb[ireplace] <= entry;
                ivalid[ireplace] <= 1;
                ireplace <= ireplace + 1'b1;
            end else begin
                dtlb[dreplace] <= entry;
                dvalid[dreplace] <= 1;
                dreplace <= dreplace + 1'b1;
            end
        end
    endtask

    always_ff @(posedge clk) begin
        if (reset) begin
            phase <= IDLE;
            ireplace <= 0;
            dreplace <= 0;
            ivalid <= 0;
            dvalid <= 0;
        end else begin
            if (flush) begin
                ivalid <= 0;
                dvalid <= 0;
            end
            case (phase)
                IDLE: if (request) begin
                    va <= addr;
                    privilege <= privilege_in;
                    pa <= addr;
                    req_data <= write_data;
                    req_mask <= byte_mask;
                    req_size <= size;
                    req_fetch <= fetch;
                    req_write <= write_req;
                    req_read <= read_req;
                    req_atomic <= atomic;
                    req_check <= check_only;
                    phase <= (privilege_in != 3 && satp[63:60] == 8) ? LOOKUP : ACCESS;
                end
                LOOKUP: begin
                    if (!canonical) phase <= PAGE_FAULT;
                    else if (hit && !permission(cached.perm)) phase <= PAGE_FAULT;
                    else if (hit && (!wants_write || cached.perm[5])) begin
                        pa <= physical(cached.ppn,cached.level,va);
                        phase <= ACCESS;
                    end else begin
                        table_ppn <= satp[43:0];
                        walk_level <= 2;
                        phase <= WALK;
                    end
                end
                WALK: phase <= bus_req ? WAIT_PTE : ACCESS_FAULT;
                WAIT_PTE: if (bus_resp) begin
                    if (bus_err) phase <= ACCESS_FAULT;
                    else if (invalid_pte) phase <= PAGE_FAULT;
                    else if (leaf) begin
                        if (!permission({bus_data[7:6],bus_data[4:1]}) ||
                            (walk_level != 0 && bus_data[18:10] != 0) ||
                            (walk_level == 2 && bus_data[27:19] != 0)) phase <= PAGE_FAULT;
                        else begin
                            pa <= physical(bus_data[53:10],walk_level,va);
                            if (!req_check && (!bus_data[6] || (wants_write && !bus_data[7]))) begin
                                update_value <= bus_data | (wants_write ? 64'hc0 : 64'h40);
                                candidate <= {vpn,bus_data[53:10],walk_level,
                                              (wants_write || bus_data[7]),1'b1,bus_data[4:1]};
                                phase <= UPDATE;
                            end else begin
                                if (!req_check) cache_translation({vpn,bus_data[53:10],walk_level,bus_data[7:6],bus_data[4:1]});
                                phase <= ACCESS;
                            end
                        end
                    end else if (walk_level == 0 || |bus_data[7:6] || bus_data[4]) phase <= PAGE_FAULT;
                    else begin
                        table_ppn <= bus_data[53:10];
                        walk_level <= walk_level - 1'b1;
                        phase <= WALK;
                    end
                end
                UPDATE: phase <= bus_req ? WAIT_UPDATE : ACCESS_FAULT;
                WAIT_UPDATE: if (bus_resp) begin
                    if (bus_err) phase <= ACCESS_FAULT;
                    else begin
                        cache_translation(candidate);
                        phase <= ACCESS;
                    end
                end
                ACCESS: if (req_check && permitted && atomic_target) phase <= CHECK_SUCCESS;
                        else phase <= bus_req ? WAIT_ACCESS : ACCESS_FAULT;
                WAIT_ACCESS: if (bus_resp) phase <= IDLE;
                default: phase <= IDLE;
            endcase
        end
    end
endmodule
