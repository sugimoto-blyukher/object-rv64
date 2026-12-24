module rv64 #(
    parameter logic FETCH_REUSE = 1,
    parameter logic HAS_DDR = 0,
    parameter logic SUPERVISOR = 0,
    parameter integer TCM_BYTES = 128 * 1024,
    parameter logic REGISTER_WRITEBACK = 0
) (
    input logic clk, reset, halt,
    output logic idle,
    output logic [63:0] pc,
    output logic bus_req, bus_write, bus_fetch,
    output logic [63:0] bus_addr, bus_wdata,
    output logic [7:0] bus_mask,
    input logic bus_resp, bus_err,
    output logic fence_i,
    input logic fence_done, fence_error,
    input logic [63:0] bus_data,
    input logic [63:0] mtime,
    input logic msip, mtip, meip, seip,
    output logic [319:0] perf,
    output logic trace_valid, trace_trap,
    output logic [63:0] trace_pc, trace_data,
    output logic [31:0] trace_insn,
    output logic [4:0] trace_rd,
    output logic [1:0] trace_privilege, trace_memory,
    output logic [63:0] trace_address, trace_store_data,
    output logic [7:0] trace_mask
);
    typedef enum logic [3:0] {
        BOUNDARY, FETCH_WAIT, SPLIT_START, SPLIT_WAIT, DECODE, EXECUTE,
        LS_START, LS_WAIT, MULTIPLY, DIVIDE, WFI,
        ATOMIC_WRITE, ATOMIC_WAIT, FENCE_WAIT
    } phase_t;
    (* fsm_encoding = SUPERVISOR ? "none" : "auto" *) phase_t phase;
    logic request, store, fetch, response, error, page_fault;
    logic [63:0] addr, wdata, rdata;
    logic [7:0] mask;
    logic [1:0] privilege, mpp;
    logic spp, sie, spie, sum, mxr, mprv, tvm, tw, tsr;
    logic [63:0] satp, stvec, sscratch, sepc, scause, stval, medeleg, mideleg;
    logic [63:0] pmpcfg;
    logic [239:0] pmpaddr;
    logic [2:0] mcounteren, scounteren, mcountinhibit;
    logic translation_flush;
    localparam [63:0] S_MASK = 64'h00000002000c0122;
    localparam [63:0] S_INTERRUPTS = 64'h222;
    logic [63:0] regs [0:31];
    logic [4:0] wb_rd;
    logic [63:0] wb_data;
    logic [63:0] cycles, retired, branches, taken, traps;
    logic [63:0] mtvec, mscratch, mepc, mcause, mtval, mie;
    logic mstatus_mie, mstatus_mpie;
    logic [63:0] stored_mip;
    wire [63:0] mip = stored_mip | {52'b0,meip,1'b0,seip,1'b0,mtip,3'b0,msip,3'b0};
    wire [63:0] pending = mip & mie;
    wire [63:0] irq_m = pending & ~mideleg;
    wire [63:0] irq_s = pending & mideleg;
    wire [63:0] enabled_m = (privilege != 3 || mstatus_mie) ? irq_m : 64'b0;
    wire [63:0] enabled_s = (privilege == 0 || (privilege == 1 && sie)) ? irq_s : 64'b0;
    wire [63:0] eligible = enabled_m | enabled_s;
    wire [1:0] effective = (!fetch && privilege == 3 && mprv) ? mpp : privilege;
    logic [63:0] fetch_word, fetch_tag;
    logic fetch_valid;
    logic [15:0] low_half;
    logic [31:0] raw, insn, expanded;
    logic [63:0] a, b;
    wire [6:0] op = insn[6:0], f7 = insn[31:25];
    wire [2:0] f3 = insn[14:12];
    wire [4:0] rd = insn[11:7];
    wire short_insn = raw[1:0] != 3;
    wire [63:0] next_pc = pc + (short_insn ? 64'd2 : 64'd4);
    wire [63:0] imm_i = {{52{insn[31]}},insn[31:20]};
    wire [63:0] imm_s = {{52{insn[31]}},insn[31:25],insn[11:7]};
    wire [63:0] imm_b = {{52{insn[31]}},insn[7],insn[30:25],insn[11:8],1'b0};
    wire [63:0] imm_j = {{44{insn[31]}},insn[19:12],insn[20],insn[30:21],1'b0};
    wire [63:0] imm_u = {{32{insn[31]}},insn[31:12],12'b0};
    wire [63:0] ls_addr = a + (op == 7'h23 ? imm_s : imm_i);
    logic [63:0] ls_saved_addr, ls_saved_data;
    logic [7:0] ls_mask;
    logic [63:0] alu_result, csr_old, csr_new;
    logic alu_legal, csr_exists, branch_true;
    wire alu_word = op == 7'h1b || op == 7'h3b;
    wire alu_imm = op == 7'h13 || op == 7'h1b;
    wire [63:0] rhs = alu_imm ? imm_i : b;
    wire [5:0] shift = {(!alu_word && rhs[5]),rhs[4:0]};
    wire [63:0] csr_source = f3[2] ? {59'b0,insn[19:15]} : a;
    wire csr_write = f3[1:0] == 1 || insn[19:15] != 0;
    wire [11:0] csr_addr = insn[31:20];
    wire [63:0] mstatus = (SUPERVISOR ? 64'ha00000000 : 64'b0) |
        {41'b0,tsr,tw,tvm,mxr,sum,mprv,4'b0,mpp,2'b0,spp,mstatus_mpie,1'b0,spie,
         1'b0,mstatus_mie,1'b0,sie,1'b0};
    localparam logic [4:0] LR = 5'b00010, SC = 5'b00011;
    wire [4:0] amo = insn[31:27];
    wire atomic_word = f3 == 2;
    localparam integer TCM_ADDR_BITS = $clog2(TCM_BYTES);
    wire atomic_ram = SUPERVISOR || a[63:TCM_ADDR_BITS] == (64'h20000000 >> TCM_ADDR_BITS) || (HAS_DDR && a[63:28] == 8);
    logic reservation_valid;
    logic [63:0] reservation_addr, atomic_old;
    logic reservation_word;
    logic [63:0] amo_lhs, amo_rhs, amo_value;
    wire [63:0] lane_data = rdata >> {ls_saved_addr[2:0],3'b0};
    wire [7:0] base_mask = (8'h01 << (1 << f3[1:0])) - 1'b1;
    logic [63:0] loaded;

    logic [128:0] product;
    wire mul_a_signed = f3 == 1 || f3 == 2;
    wire mul_b_signed = f3 == 1;
    wire signed [64:0] mul_a = {mul_a_signed && a[63],a};
    wire signed [64:0] mul_b = {mul_b_signed && b[63],b};
    logic [63:0] quotient, divisor, remainder;
    logic [6:0] iterations;
    logic negate_q, negate_r;
    wire [63:0] dividend_initial = alu_word ? (f3[0] ? {32'b0,a[31:0]} :
                                                {{32{a[31]}},a[31:0]}) : a;
    wire [63:0] divisor_initial = alu_word ? (f3[0] ? {32'b0,b[31:0]} :
                                               {{32{b[31]}},b[31:0]}) : b;
    wire [64:0] trial = {remainder,quotient[63]} - {1'b0,divisor};
    wire [63:0] next_remainder = trial[64] ? {remainder[62:0],quotient[63]} : trial[63:0];
    wire [63:0] next_quotient = {quotient[62:0],!trial[64]};
    wire [63:0] div_result = f3[1] ? (negate_r ? -next_remainder : next_remainder) :
                                              (negate_q ? -next_quotient : next_quotient);

    assign fence_i = phase == FENCE_WAIT && !reset;
    assign idle = reset || (halt && (phase == BOUNDARY || phase == WFI));
    assign perf = {traps,taken,branches,retired,cycles};
    assign fetch = phase == BOUNDARY || phase == SPLIT_START;
    assign request = !reset && ((phase == BOUNDARY && !halt && eligible == 0 &&
                     !(FETCH_REUSE && !SUPERVISOR && fetch_valid && pc[63:3] == fetch_tag[63:3]))
                     || phase == SPLIT_START || phase == LS_START || phase == ATOMIC_WRITE);
    assign store = (phase == LS_START && op == 7'h23) || phase == ATOMIC_WRITE;
    assign addr = (phase == LS_START || phase == ATOMIC_WRITE) ? ls_saved_addr : phase == SPLIT_START ?
                  (SUPERVISOR ? pc + 64'd2 : {pc[63:3],3'b0} + 64'd8) :
                  SUPERVISOR ? pc : {pc[63:3],3'b0};
    assign mask = ls_mask;
    assign wdata = ls_saved_data;
    wire [63:0] fetched = phase == BOUNDARY ? fetch_word : rdata;
    wire [31:0] window = 32'(fetched >> {pc[2:1],4'b0});
    wire [15:0] next_half = 16'(rdata >> {(pc[2:1]+2'd1),4'b0});
    generate if (SUPERVISOR) begin: translated
        sv39 #(.TCM_BYTES(TCM_BYTES),.HAS_DDR(HAS_DDR)) memory_access (
            .clk,.reset,.flush(translation_flush),.request,.fetch,.write_req(store),
            .read_req(!fetch && !store),.atomic(!fetch && op == 7'h2f),
            .check_only(phase == ATOMIC_WRITE && amo == SC && atomic_old != 0),.addr,.write_data(wdata),.byte_mask(mask),
            .size(fetch ? 3'd1 : {1'b0,f3[1:0]}),.privilege_in(effective),
            .satp,.sum,.mxr,.pmp_cfg(pmpcfg),.pmp_entries(pmpaddr),
            .response,.access_fault(error),.page_fault,.data(rdata),
            .bus_req,.bus_fetch,.bus_write,.bus_addr,.bus_wdata,.bus_mask,.bus_resp,.bus_err,.bus_data
        );
    end else begin: physical
        assign bus_req = request;
        assign bus_fetch = fetch;
        assign bus_write = store;
        assign bus_addr = addr;
        assign bus_wdata = wdata;
        assign bus_mask = mask;
        assign response = bus_resp;
        assign error = bus_err;
        assign page_fault = 0;
        assign rdata = bus_data;
    end endgenerate
    rvc compressed(raw[15:0], expanded);
    wire [31:0] decoded = short_insn ? expanded : raw;

    function automatic [63:0] sextw(input [31:0] value);
        sextw = {{32{value[31]}},value};
    endfunction

    task automatic commit(input [63:0] target, input [4:0] dest, input [63:0] value);
        begin
            if (REGISTER_WRITEBACK) begin
                wb_rd <= dest;
                wb_data <= value;
            end else if (dest != 0) regs[dest] <= value;
            trace_valid <= 1;
            trace_pc <= pc;
            trace_privilege <= privilege;
            trace_insn <= raw;
            trace_rd <= dest;
            trace_data <= value;
            if (!mcountinhibit[2]) retired <= retired + 1'b1;
            pc <= target;
            phase <= BOUNDARY;
        end
    endtask

    task automatic trap(input logic interrupt, input [5:0] cause, input [63:0] value);
        begin
            reservation_valid <= 0;
            if (privilege != 3 && (interrupt ? mideleg[cause] : medeleg[cause])) begin
                sepc <= pc;
                scause <= {interrupt,57'b0,cause};
                stval <= value;
                spie <= sie;
                sie <= 0;
                spp <= privilege[0];
                privilege <= 1;
                pc <= {stvec[63:2],2'b0} + ((interrupt && stvec[0]) ? {56'b0,cause,2'b0} : 64'b0);
            end else begin
                mepc <= pc;
                mcause <= {interrupt,57'b0,cause};
                mtval <= value;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie <= 0;
                mpp <= privilege;
                privilege <= 3;
                pc <= {mtvec[63:2],2'b0} + ((interrupt && mtvec[0]) ? {56'b0,cause,2'b0} : 64'b0);
            end
            fetch_valid <= 0;
            trace_valid <= 1;
            trace_trap <= 1;
            trace_pc <= pc;
            trace_privilege <= privilege;
            trace_insn <= raw;
            trace_rd <= 0;
            trace_data <= {interrupt,57'b0,cause};
            phase <= BOUNDARY;
            traps <= traps + 1'b1;
        end
    endtask

    task automatic memory_trace(input logic written);
        begin
            trace_memory <= written ? 2'd2 : 2'd1;
            trace_address <= ls_saved_addr;
            trace_mask <= base_mask << ls_saved_addr[2:0];
            trace_store_data <= ls_saved_data;
        end
    endtask

    task automatic take_window;
        begin
            if (window[1:0] != 3) begin
                raw <= {16'b0,window[15:0]};
                phase <= DECODE;
            end else if (pc[2:1] == 3 || (SUPERVISOR && pc[1])) begin
                low_half <= window[15:0];
                phase <= SPLIT_START;
            end else begin
                raw <= window;
                phase <= DECODE;
            end
        end
    endtask

    always_comb begin
        case (f3)
            0: branch_true = a == b;
            1: branch_true = a != b;
            4: branch_true = $signed(a) < $signed(b);
            5: branch_true = $signed(a) >= $signed(b);
            6: branch_true = a < b;
            7: branch_true = a >= b;
            default: branch_true = 0;
        endcase
        alu_legal = alu_imm || f7 == 0 || (f7 == 7'h20 && (f3 == 0 || f3 == 5));
        alu_result = 0;
        case (f3)
            0: alu_result = (!alu_imm && insn[30]) ? a - rhs : a + rhs;
            1: begin
                alu_result = a << shift;
                if (alu_imm && (insn[31:26] != 0 || (alu_word && insn[25])))
                    alu_legal = 0;
            end
            2: alu_result = {63'b0,$signed(a) < $signed(rhs)};
            3: alu_result = {63'b0,a < rhs};
            4: alu_result = a ^ rhs;
            5: begin
                if (alu_word) begin
                    if (insn[30]) alu_result = 64'($signed(a[31:0]) >>> shift);
                    else alu_result = {32'b0,a[31:0] >> shift};
                end else begin
                    if (insn[30]) alu_result = $signed(a) >>> shift;
                    else alu_result = a >> shift;
                end
                if (alu_imm && ((insn[31:26] != 0 && insn[31:26] != 6'h10) ||
                                (alu_word && insn[25])))
                    alu_legal = 0;
            end
            6: alu_result = a | rhs;
            7: alu_result = a & rhs;
        endcase
        if (alu_word && f3 != 0 && f3 != 1 && f3 != 5) alu_legal = 0;
        case (f3)
            0: loaded = {{56{lane_data[7]}},lane_data[7:0]};
            1: loaded = {{48{lane_data[15]}},lane_data[15:0]};
            2: loaded = sextw(lane_data[31:0]);
            3: loaded = lane_data;
            4: loaded = {56'b0,lane_data[7:0]};
            5: loaded = {48'b0,lane_data[15:0]};
            default: loaded = {32'b0,lane_data[31:0]};
        endcase

        amo_lhs = atomic_word ? sextw(lane_data[31:0]) : lane_data;
        amo_rhs = atomic_word ? sextw(b[31:0]) : b;
        case (amo)
            5'b00000: amo_value = amo_lhs + amo_rhs;
            5'b00100: amo_value = amo_lhs ^ amo_rhs;
            5'b01100: amo_value = amo_lhs & amo_rhs;
            5'b01000: amo_value = amo_lhs | amo_rhs;
            5'b10000: amo_value = $signed(amo_lhs) < $signed(amo_rhs) ? amo_lhs : amo_rhs;
            5'b10100: amo_value = $signed(amo_lhs) > $signed(amo_rhs) ? amo_lhs : amo_rhs;
            5'b11000: amo_value = amo_lhs < amo_rhs ? amo_lhs : amo_rhs;
            5'b11100: amo_value = amo_lhs > amo_rhs ? amo_lhs : amo_rhs;
            default: amo_value = amo_rhs;
        endcase
        csr_exists = 1;
        case (csr_addr)
            'h300: csr_old = mstatus;
            'h301: csr_old = SUPERVISOR ? 64'h8000000000141105 : 64'h8000000000001105;
            'h100: csr_old = mstatus & S_MASK;
            'h104: csr_old = mie & mideleg;
            'h105: csr_old = stvec;
            'h106: csr_old = {61'b0,scounteren};
            'h140: csr_old = sscratch;
            'h141: csr_old = sepc;
            'h142: csr_old = scause;
            'h143: csr_old = stval;
            'h144: csr_old = mip & mideleg;
            'h180: csr_old = satp;
            'h302: csr_old = medeleg;
            'h303: csr_old = mideleg;
            'h306: csr_old = {61'b0,mcounteren};
            'h310: csr_old = 0;
            'h320: csr_old = {61'b0,mcountinhibit};
            'h3a0: csr_old = pmpcfg;
            'h3b0,'h3b1,'h3b2,'h3b3,'h3b4,'h3b5,'h3b6,'h3b7:
                csr_old = {34'b0,pmpaddr[csr_addr[2:0]*30 +:30]};
            'h304: csr_old = mie;
            'h305: csr_old = mtvec;
            'h340: csr_old = mscratch;
            'h341: csr_old = mepc;
            'h342: csr_old = mcause;
            'h343: csr_old = mtval;
            'h344: csr_old = mip;
            'hb00,'hc00: csr_old = cycles;
            'hc01: csr_old = mtime;
            'hb02,'hc02: csr_old = retired;
            'hf11,'hf12,'hf13,'hf14,'hf15: csr_old = 0;
            default: begin
                csr_old = 0;
                csr_exists = 0;
            end
        endcase
        case (f3[1:0])
            1: csr_new = csr_source;
            2: csr_new = csr_old | csr_source;
            default: csr_new = csr_old & ~csr_source;
        endcase
    end

    wire counter_access = csr_addr == 12'hc00 || csr_addr == 12'hc01 || csr_addr == 12'hc02;
    wire counter_enabled = (privilege == 3 || mcounteren[csr_addr[1:0]]) &&
                           (privilege != 0 || scounteren[csr_addr[1:0]]);
    function automatic [7:0] legal_pmp(input [7:0] attr);
        legal_pmp = {attr[7],2'b0,attr[4:2],attr[1] && attr[0],attr[0]};
    endfunction

    always_ff @(posedge clk) begin
        if (REGISTER_WRITEBACK) begin
            if (!reset && wb_rd != 0) regs[wb_rd] <= wb_data;
            wb_rd <= 0;
        end
        translation_flush <= 0;
        trace_valid <= 0;
        trace_trap <= 0;
        trace_memory <= 0;
        if (reset) begin
            phase <= BOUNDARY;
            pc <= 64'h10000;
            fetch_valid <= 0;
            reservation_valid <= 0;
            cycles <= 0;
            retired <= 0;
            branches <= 0;
            taken <= 0;
            traps <= 0;
            mstatus_mie <= 0;
            mstatus_mpie <= 0;
            privilege <= 3;
            mpp <= SUPERVISOR ? 2'd0 : 2'd3;
            {spp,sie,spie,sum,mxr,mprv,tvm,tw,tsr} <= 0;
            {satp,stvec,sscratch,sepc,scause,stval,medeleg,mideleg} <= 0;
            {mcounteren,scounteren,mcountinhibit} <= 0;
            pmpcfg <= 0;
            pmpaddr <= 0;
            mtvec <= 0;
            mscratch <= 0;
            mepc <= 0;
            mcause <= 0;
            mtval <= 0;
            mie <= 0;
            stored_mip <= 0;
        end else if (!idle) begin
            if (!mcountinhibit[0]) cycles <= cycles + 1'b1;
            case (phase)
                BOUNDARY: begin
                    if (eligible != 0) begin
                        if (eligible[11]) trap(1,11,0);
                        else if (eligible[3]) trap(1,3,0);
                        else if (eligible[7]) trap(1,7,0);
                        else if (eligible[9]) trap(1,9,0);
                        else if (eligible[1]) trap(1,1,0);
                        else trap(1,5,0);
                    end else if (request) phase <= FETCH_WAIT;
                    else take_window();
                end
                FETCH_WAIT: if (response) begin
                    if (page_fault || error) trap(0,page_fault ? 6'd12 : 6'd1,pc);
                    else begin
                        fetch_tag <= pc;
                        fetch_word <= rdata;
                        fetch_valid <= 1;
                        take_window();
                    end
                end
                SPLIT_START: phase <= SPLIT_WAIT;
                SPLIT_WAIT: if (response) begin
                    if (page_fault || error) trap(0,page_fault ? 6'd12 : 6'd1,pc + 64'd2);
                    else begin
                        fetch_tag <= pc + 64'd2;
                        fetch_word <= rdata;
                        fetch_valid <= 1;
                        raw <= {next_half,low_half};
                        phase <= DECODE;
                    end
                end
                DECODE: begin
                    insn <= decoded;
                    a <= decoded[19:15] == 0 ? 64'b0 : regs[decoded[19:15]];
                    b <= decoded[24:20] == 0 ? 64'b0 : regs[decoded[24:20]];
                    phase <= EXECUTE;
                end
                EXECUTE: case (op)
                    'h37: commit(next_pc,rd,imm_u);
                    'h17: commit(next_pc,rd,pc+imm_u);
                    'h6f: commit(pc+imm_j,rd,next_pc);
                    'h67: if (f3 == 0) commit((a+imm_i) & ~64'd1,rd,next_pc);
                          else trap(0,2,{32'b0,raw});
                    'h63: if (f3 != 2 && f3 != 3) begin
                        branches <= branches + 1'b1;
                        if (branch_true) taken <= taken + 1'b1;
                        commit(branch_true ? pc+imm_b : next_pc,0,0);
                    end else trap(0,2,{32'b0,raw});
                    'h03,'h23: begin
                        if ((op == 7'h23 && f3 > 3) || f3 == 7) trap(0,2,{32'b0,raw});
                        else if (({5'b0,ls_addr[2:0]} & ((8'h01 << f3[1:0]) - 1'b1)) != 0)
                            trap(0,op == 7'h23 ? 6'd6 : 6'd4,ls_addr);
                        else begin
                            ls_saved_addr <= ls_addr;
                            ls_saved_data <= b << {ls_addr[2:0],3'b0};
                            ls_mask <= base_mask << ls_addr[2:0];
                            phase <= LS_START;
                        end
                    end
                    'h2f: begin
                        if ((f3 != 2 && f3 != 3) || (amo == LR && insn[24:20] != 0) ||
                            !(amo == LR || amo == SC || amo == 0 || amo == 1 ||
                              amo == 4 || amo == 8 || amo == 12 || amo >= 16 && amo[1:0] == 0))
                            trap(0,2,{32'b0,raw});
                        else if (a[1:0] != 0 || (!atomic_word && a[2]))
                            trap(0,amo == LR ? 6'd4 : 6'd6,a);
                        else if (!atomic_ram) trap(0,amo == LR ? 6'd5 : 6'd7,a);
                        else begin
                            ls_saved_addr <= a;
                            ls_saved_data <= b << {a[2:0],3'b0};
                            ls_mask <= amo == LR ? 8'b0 : atomic_word ? (a[2] ? 8'hf0 : 8'h0f) : 8'hff;
                            if (amo == SC) begin
                                reservation_valid <= 0;
                                atomic_old <= 0;
                                if (reservation_valid && reservation_addr == a &&
                                    reservation_word == atomic_word) phase <= ATOMIC_WRITE;
                                else if (SUPERVISOR) begin
                                    atomic_old <= 1;
                                    phase <= ATOMIC_WRITE;
                                end else commit(next_pc,rd,1);
                            end else phase <= LS_START;
                        end
                    end
                    'h13,'h1b,'h33,'h3b: begin
                        if (!alu_imm && f7 == 1) begin
                            if (alu_word && f3 > 0 && f3 < 4) trap(0,2,{32'b0,raw});
                            else if (f3 < 4) begin
                                product <= 129'(mul_a * mul_b);
                                phase <= MULTIPLY;
                            end else if (divisor_initial == 0) begin
                                if (!f3[1]) commit(next_pc,rd,'1);
                                else commit(next_pc,rd,alu_word ? sextw(a[31:0]) : a);
                            end else begin
                                negate_q <= !f3[0] && (dividend_initial[63] ^ divisor_initial[63]);
                                negate_r <= !f3[0] && dividend_initial[63];
                                quotient <= !f3[0] && dividend_initial[63] ? -dividend_initial : dividend_initial;
                                divisor <= !f3[0] && divisor_initial[63] ? -divisor_initial : divisor_initial;
                                remainder <= 0;
                                iterations <= 64;
                                phase <= DIVIDE;
                            end
                        end else if (alu_legal) commit(next_pc,rd,alu_word ? sextw(alu_result[31:0]) : alu_result);
                        else trap(0,2,{32'b0,raw});
                    end
                    'h0f: if (f3 == 0 || f3 == 1) begin
                        if (f3 == 1) fetch_valid <= 0;
                        if (f3 == 1 && HAS_DDR) phase <= FENCE_WAIT;
                        else commit(next_pc,0,0);
                    end else trap(0,2,{32'b0,raw});
                    'h73: if (f3 != 0) begin
                        if (f3 == 4 || !csr_exists || (csr_addr[11:10] == 3 && csr_write) ||
                            csr_addr[9:8] > privilege || (!SUPERVISOR && csr_addr[9:8] == 1) ||
                            (counter_access && !counter_enabled) ||
                            (csr_addr == 12'h180 && privilege == 1 && tvm))
                            trap(0,2,{32'b0,raw});
                        else begin
                            commit(next_pc,rd,csr_old);
                            if (csr_write) case (csr_addr)
                                'h300: begin
                                    mstatus_mie <= csr_new[3];
                                    mstatus_mpie <= csr_new[7];
                                    if (SUPERVISOR) begin
                                        {tsr,tw,tvm,mxr,sum,mprv} <= csr_new[22:17];
                                        if (csr_new[12:11] != 2) mpp <= csr_new[12:11];
                                        {spp,spie,sie} <= {csr_new[8],csr_new[5],csr_new[1]};
                                    end
                                end
                                'h100: begin
                                    {mxr,sum} <= csr_new[19:18];
                                    {spp,spie,sie} <= {csr_new[8],csr_new[5],csr_new[1]};
                                end
                                'h104: mie <= (mie & ~mideleg) | (csr_new & mideleg);
                                'h105: stvec <= csr_new & ~64'd2;
                                'h106: scounteren <= csr_new[2:0];
                                'h140: sscratch <= csr_new;
                                'h141: sepc <= csr_new & ~64'd1;
                                'h142: scause <= csr_new;
                                'h143: stval <= csr_new;
                                'h144: stored_mip <= (stored_mip & ~(mideleg & 64'd2)) |
                                                     (csr_new & mideleg & 64'd2);
                                'h180: if (csr_new[63:60] == 0 || csr_new[63:60] == 8) begin
                                    satp <= csr_new[63:60] == 0 ? 64'b0 : {4'd8,16'b0,csr_new[43:0]};
                                    reservation_valid <= 0;
                                    fetch_valid <= 0;
                                    translation_flush <= 1;
                                end
                                'h302: if (SUPERVISOR) medeleg <= csr_new & 64'hb3ff;
                                'h303: if (SUPERVISOR) mideleg <= csr_new & S_INTERRUPTS;
                                'h306: mcounteren <= csr_new[2:0];
                                'h320: mcountinhibit <= csr_new[2:0] & 3'b101;
                                'h3a0: if (SUPERVISOR) begin
                                    for (integer j=0;j<8;j=j+1)
                                        if (!pmpcfg[j*8+7]) pmpcfg[j*8 +:8] <= legal_pmp(csr_new[j*8 +:8]);
                                    fetch_valid <= 0;
                                end
                                'h3b0,'h3b1,'h3b2,'h3b3,'h3b4,'h3b5,'h3b6,'h3b7:
                                    if (SUPERVISOR && !pmpcfg[csr_addr[2:0]*8+7] &&
                                        (csr_addr[2:0] == 7 ||
                                         !pmpcfg[8*(int'(csr_addr[2:0])+1)+7] ||
                                         pmpcfg[8*(int'(csr_addr[2:0])+1)+3 +:2] != 1)) begin
                                        pmpaddr[csr_addr[2:0]*30 +:30] <= csr_new[29:0];
                                        fetch_valid <= 0;
                                    end
                                'h304: mie <= csr_new & (SUPERVISOR ? 64'haaa : 64'h888);
                                'h305: mtvec <= csr_new & ~64'd2;
                                'h340: mscratch <= csr_new;
                                'h341: mepc <= csr_new & ~64'd1;
                                'h342: mcause <= csr_new;
                                'h343: mtval <= csr_new;
                                // SEIP reads include the external interrupt level. CSR set/clear
                                // updates only the software-pending bits, even while SEIP is high.
                                'h344: if (SUPERVISOR) case (f3[1:0])
                                    1: stored_mip <= csr_source & S_INTERRUPTS;
                                    2: stored_mip <= stored_mip | (csr_source & S_INTERRUPTS);
                                    default: stored_mip <= stored_mip & ~(csr_source & S_INTERRUPTS);
                                endcase
                                'hb00: cycles <= csr_new;
                                'hb02: retired <= csr_new;
                                default: begin end
                            endcase
                        end
                    end else if (insn[31:25] == 7'h09 && rd == 0 && SUPERVISOR &&
                                 privilege != 0 && !(privilege == 1 && tvm)) begin
                        translation_flush <= 1;
                        fetch_valid <= 0;
                        reservation_valid <= 0;
                        commit(next_pc,0,0);
                    end else case (insn)
                        32'h00000073: trap(0,privilege == 3 ? 6'd11 : privilege == 1 ? 6'd9 : 6'd8,0);
                        32'h00100073: trap(0,3,pc);
                        32'h30200073: if (privilege == 3) begin
                            mstatus_mie <= mstatus_mpie;
                            mstatus_mpie <= 1;
                            privilege <= mpp;
                            reservation_valid <= 0;
                            if (mpp != 3) mprv <= 0;
                            mpp <= SUPERVISOR ? 2'd0 : 2'd3;
                            fetch_valid <= 0;
                            commit(mepc,0,0);
                        end else trap(0,2,{32'b0,raw});
                        32'h10200073: if (SUPERVISOR && privilege != 0 && !(privilege == 1 && tsr)) begin
                            sie <= spie;
                            spie <= 1;
                            privilege <= {1'b0,spp};
                            reservation_valid <= 0;
                            spp <= 0;
                            mprv <= 0;
                            fetch_valid <= 0;
                            commit(sepc,0,0);
                        end else trap(0,2,{32'b0,raw});
                        32'h10500073: if (privilege != 0 && !(privilege == 1 && tw)) begin
                            commit(next_pc,0,0);
                            if (pending == 0) phase <= WFI;
                        end else trap(0,2,{32'b0,raw});
                        default: trap(0,2,{32'b0,raw});
                    endcase
                    default: trap(0,2,{32'b0,raw});
                endcase
                LS_START: phase <= LS_WAIT;
                LS_WAIT: if (response) begin
                    if (error || page_fault)
                        trap(0,(op == 7'h23 || (op == 7'h2f && amo != LR)) ?
                               (page_fault ? 6'd15 : 6'd7) : (page_fault ? 6'd13 : 6'd5),ls_saved_addr);
                    else if (op == 7'h2f) begin
                        if (amo == LR) begin
                            reservation_valid <= 1;
                            reservation_addr <= ls_saved_addr;
                            reservation_word <= atomic_word;
                            commit(next_pc,rd,amo_lhs);
                            memory_trace(0);
                        end else begin
                            ls_saved_data <= amo_value << {ls_saved_addr[2:0],3'b0};
                            atomic_old <= amo_lhs;
                            reservation_valid <= 0;
                            phase <= ATOMIC_WRITE;
                        end
                    end else begin
                        if (op == 7'h23) reservation_valid <= 0;
                        commit(next_pc,op == 7'h23 ? 5'b0 : rd,loaded);
                        memory_trace(op == 7'h23);
                    end
                end
                ATOMIC_WRITE: phase <= ATOMIC_WAIT;
                ATOMIC_WAIT: if (response) begin
                    if (error || page_fault) trap(0,page_fault ? 6'd15 : 6'd7,ls_saved_addr);
                    else begin
                        commit(next_pc,rd,atomic_old);
                        if (amo != SC || atomic_old == 0) memory_trace(1);
                    end
                end
                MULTIPLY: commit(next_pc,rd,alu_word ? sextw(product[31:0]) :
                                           f3 == 0 ? product[63:0] : product[127:64]);
                DIVIDE: begin
                    quotient <= next_quotient;
                    remainder <= next_remainder;
                    iterations <= iterations - 1'b1;
                    if (iterations == 1)
                        commit(next_pc,rd,alu_word ? sextw(div_result[31:0]) : div_result);
                end
                FENCE_WAIT: if (fence_done) begin
                    if (fence_error) trap(0,1,pc);
                    else commit(next_pc,0,0);
                end
                WFI: if (pending != 0) phase <= BOUNDARY;
                default: phase <= BOUNDARY;
            endcase
        end
    end
endmodule
