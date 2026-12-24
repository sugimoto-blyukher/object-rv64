module soc #(
    parameter integer CLOCK_HZ = 100000000,
    parameter logic FETCH_REUSE = 1,
    parameter logic HAS_DDR = 0,
    parameter logic SUPERVISOR = 0,
    parameter logic CPU_ENABLED = 1,
    parameter integer TCM_BYTES = HAS_DDR && CPU_ENABLED ? 32 * 1024 : 128 * 1024,
    parameter logic ENABLE_CACHES = 1,
    parameter logic REGISTER_WRITEBACK = 0,
    parameter ROM_FILE = "build/boot.hex",
    parameter integer ICACHE_SETS = 128,
    parameter integer ICACHE_WAYS = 1,
    parameter integer DCACHE_SETS = 128,
    parameter integer DCACHE_WAYS = 1
) (
    input logic clk, reset,
    input logic rx_valid, rx_error,
    input logic [7:0] rx_data,
    input logic tx_ready,
    output logic tx_valid,
    output logic [7:0] tx_data,
    input logic ddr_ready, ddr_response, ddr_error,
    input logic [63:0] ddr_rdata,
    output logic ddr_request, ddr_write,
    output logic [27:0] ddr_address,
    output logic [63:0] ddr_wdata,
    output logic [7:0] ddr_mask,
    output logic trace_valid, trace_trap,
    output logic [63:0] trace_pc, trace_data,
    output logic [31:0] trace_insn,
    output logic [4:0] trace_rd,
    output logic [1:0] trace_privilege, trace_memory,
    output logic [63:0] trace_address, trace_store_data,
    output logic [7:0] trace_mask
);
    logic cpu_reset, cpu_idle, halt_request;
    logic [63:0] boot_entry, dtb, pc;
    logic [319:0] perf;
    logic host_req, host_store, host_response, host_error, host_tcm;
    logic [7:0] host_ram_data;
    logic ddr_pending, ddr_from_host;
    logic fence_i, fence_done, fence_error, cache_quiescent;
    logic cache_req, cache_write, cache_resp, cache_err;
    logic [27:0] cache_addr;
    logic [63:0] cache_wdata, cache_data;
    logic [7:0] cache_mask;
    logic [2:0] host_ddr_lane;
    logic [7:0] host_ddr_data;
    logic host_ddr_result;
    logic [31:0] host_addr;
    logic [7:0] host_out, host_in;
    logic req, store, fetch, response, error;
    logic [63:0] addr, wdata, rdata, tcm_q, local_q;
    logic [7:0] mask;
    wire host_ddr = HAS_DDR && host_addr[31:28] == 8;
    wire cpu_ddr = HAS_DDR && addr[63:28] == 8;
    logic [63:0] mtime, mtimecmp;
    logic msip;
    logic uart_pending, uart_irq, uart_ready;
    logic [2:0] uart_reg;
    logic [7:0] uart_write, uart_read;
    logic uart_store, uart_lane;
    logic console_push, console_pop;
    logic [4:0] console_count;
    logic [7:0] console_in, console_out;
    logic [4:0] console_space;
    logic result_valid, result_pop;
    logic [31:0] result_code;
    logic [319:0] result_perf;
    logic [1:0] result_delay;
    logic [63:0] rom [0:1023];
    initial $readmemh(ROM_FILE,rom);

    localparam integer TIMER_DIV = CLOCK_HZ / 1000000;
    logic [$clog2(TIMER_DIV)-1:0] timer_count;
    localparam integer TCM_ADDR_BITS = $clog2(TCM_BYTES);
    wire tcm_select = addr[63:TCM_ADDR_BITS] == (64'h20000000 >> TCM_ADDR_BITS);
    wire rom_select = addr[63:13] == (64'h10000 >> 13);
    wire uart_select = !fetch && addr[63:12] == (64'h10000000 >> 12) && addr[11:5] == 0;
    wire params_select = !fetch && addr[63:12] == (64'h10001000 >> 12);
    wire pmu_select = !fetch && addr[63:12] == (64'h10002000 >> 12);
    wire clint_select = !fetch && addr[63:16] == (64'h02000000 >> 16);
    wire plic_select = !fetch && addr[63:26] == (64'h0c000000 >> 26);
    logic response_tcm;

    logic [2:0] priority1, threshold_m, threshold_s;
    logic enable_m, enable_s, irq_pending, irq_claimed;
    wire meip = enable_m && irq_pending && priority1 > threshold_m;
    wire seip = enable_s && irq_pending && priority1 > threshold_s;
    logic [31:0] plic_rdata;
    always_comb case (addr[25:0])
        'h4: plic_rdata = {29'b0,priority1};
        'h1000: plic_rdata = {30'b0,irq_pending,1'b0};
        'h2000: plic_rdata = {30'b0,enable_m,1'b0};
        'h2080: plic_rdata = {30'b0,enable_s,1'b0};
        'h200000: plic_rdata = {29'b0,threshold_m};
        'h201000: plic_rdata = {29'b0,threshold_s};
        'h200004: plic_rdata = {31'b0,meip};
        'h201004: plic_rdata = {31'b0,seip};
        default: plic_rdata = 0;
    endcase

    assign host_tcm = host_addr[31:TCM_ADDR_BITS] == (32'h20000000 >> TCM_ADDR_BITS);
    assign ddr_request = (host_req && host_ddr) || cache_req;
    assign ddr_address = host_req ? host_addr[27:0] : cache_addr;
    assign ddr_write = host_req ? host_store : cache_write;
    assign ddr_wdata = host_req ? {8{host_out}} : cache_wdata;
    assign ddr_mask = host_req ? (8'b1 << host_addr[2:0]) : cache_mask;
    generate if (HAS_DDR && CPU_ENABLED && ENABLE_CACHES) begin: cached_ddr
        ddr_frontend #(.ICACHE_SETS(ICACHE_SETS),.ICACHE_WAYS(ICACHE_WAYS),
                       .DCACHE_SETS(DCACHE_SETS),.DCACHE_WAYS(DCACHE_WAYS)) cache (
            .clk,.reset,.discard(cpu_reset),.halt(halt_request),.idle_core(cpu_idle),
            .fence(fence_i),.fence_done,.fence_error,.quiescent(cache_quiescent),
            .request(req && cpu_ddr),.fetch,.write_valid(store),.addr(addr[27:0]),.wdata,.mask,
            .response(cache_resp),.error(cache_err),.data(cache_data),
            .mem_req(cache_req),.mem_write(cache_write),.mem_addr(cache_addr),
            .mem_wdata(cache_wdata),.mem_mask(cache_mask),
            .mem_resp(ddr_response && !ddr_from_host),.mem_err(ddr_error),.mem_data(ddr_rdata)
        );
    end else if (HAS_DDR && CPU_ENABLED) begin: direct_ddr
        assign cache_quiescent = 1;
        assign cache_req = req && cpu_ddr;
        assign cache_write = store;
        assign cache_addr = addr[27:0];
        assign cache_wdata = wdata;
        assign cache_mask = mask;
        assign cache_resp = ddr_response && !ddr_from_host;
        assign cache_err = ddr_error;
        assign cache_data = ddr_rdata;
        assign fence_done = fence_i;
        assign fence_error = 0;
    end else begin: no_cpu_ddr
        assign cache_quiescent = 1;
        assign cache_req = 0;
        assign cache_write = 0;
        assign cache_addr = 0;
        assign cache_wdata = 0;
        assign cache_mask = 0;
        assign cache_resp = 0;
        assign cache_err = 0;
        assign cache_data = 0;
        assign fence_done = 0;
        assign fence_error = 0;
    end endgenerate
    assign host_in = host_ddr_result ? host_ddr_data : host_ram_data;
    assign rdata = response_tcm ? tcm_q : local_q;
    generate if (CPU_ENABLED) begin: core
    rv64 #(.FETCH_REUSE(FETCH_REUSE),.HAS_DDR(HAS_DDR),.SUPERVISOR(SUPERVISOR),.TCM_BYTES(TCM_BYTES),.REGISTER_WRITEBACK(REGISTER_WRITEBACK)) cpu (
        .clk,.reset(reset || cpu_reset),.halt(halt_request),.idle(cpu_idle),.pc,
        .bus_req(req),.bus_write(store),.bus_fetch(fetch),.bus_addr(addr),.bus_wdata(wdata),
        .bus_mask(mask),.bus_resp(response),.bus_err(error),.bus_data(rdata),.fence_i,.fence_done,.fence_error,.mtime,
        .msip,.mtip(mtime >= mtimecmp),.meip,.seip,.perf,
        .trace_valid,.trace_trap,.trace_pc,.trace_data,.trace_insn,.trace_rd,
        .trace_privilege,.trace_memory,.trace_address,.trace_store_data,.trace_mask
    );
    end else begin: diagnostics
        assign cpu_idle = 1;
        assign fence_i = 0;
        assign pc = 0;
        assign perf = 0;
        assign req = 0;
        assign store = 0;
        assign fetch = 0;
        assign addr = 0;
        assign wdata = 0;
        assign mask = 0;
        assign trace_valid = 0;
        assign trace_trap = 0;
        assign trace_pc = 0;
        assign trace_data = 0;
        assign trace_insn = 0;
        assign trace_rd = 0;
        assign trace_privilege = 0;
        assign trace_memory = 0;
        assign trace_address = 0;
        assign trace_store_data = 0;
        assign trace_mask = 0;
    end endgenerate
    tcm #(.BYTES(TCM_BYTES)) ram (
        .clk,.req_a(req && tcm_select),.addr_a(addr[TCM_ADDR_BITS-1:3]),.write_a(wdata),
        .mask_a(store ? mask : 8'b0),.read_a(tcm_q),
        .req_b(host_req && host_tcm),.store_b(host_store),.addr_b(host_addr[TCM_ADDR_BITS-1:0]),
        .write_b(host_out),.read_b(host_ram_data)
    );
    uart16550 uart (
        .clk,.reset,.access_valid(uart_pending),.write_valid(uart_pending && uart_store),
        .reg_addr(uart_reg),.wdata(uart_write),.rdata(uart_read),.ready(uart_ready),.irq(uart_irq),
        .rx_push(console_push),.rx_data(console_in),.rx_space(console_space),
        .tx_count(console_count),.tx_data(console_out),.tx_pop(console_pop)
    );
    host_protocol #(.CLOCK_HZ(CLOCK_HZ),.TCM_BYTES(TCM_BYTES),.DDR_BYTES(HAS_DDR ? 32'h10000000 : 0),.RUN_SUPPORTED(CPU_ENABLED),.FRAME_BRAM(HAS_DDR && CPU_ENABLED)) management (
        .clk,.reset,.incoming_valid(rx_valid),.incoming_error(rx_error),.incoming_data(rx_data),
        .tx_ready,.tx_valid,.tx_data,.ddr_ready(HAS_DDR && ddr_ready),
        .mem_valid(host_req),.mem_write(host_store),.mem_addr(host_addr),
        .mem_wdata(host_out),.mem_done(host_response),.mem_error(host_error),.mem_rdata(host_in),
        .cpu_reset,.halt_request,.cpu_idle(cpu_idle && !response && !uart_pending && !ddr_pending && cache_quiescent),.cpu_pc(pc),
        .perf,.entry(boot_entry),.dtb,.console_space,.console_push,.console_in,
        .console_count,.console_out,.console_pop,.result_valid,.result_code,.result_perf,.result_pop
    );

    always_ff @(posedge clk) begin
        response <= 0;
        host_response <= host_req && !host_ddr;
        host_error <= !host_tcm;
        if (host_req) host_ddr_result <= 0;
        if (reset) begin
            ddr_pending <= 0;
            host_ddr_result <= 0;
            timer_count <= 0;
            mtime <= 0;
            mtimecmp <= '1;
            msip <= 0;
            uart_pending <= 0;
            result_valid <= 0;
            result_delay <= 0;
            priority1 <= 0;
            enable_m <= 0;
            enable_s <= 0;
            threshold_m <= 0;
            threshold_s <= 0;
            irq_pending <= 0;
            irq_claimed <= 0;
        end else begin
            if (ddr_request) begin
                ddr_pending <= 1;
                ddr_from_host <= host_req;
                host_ddr_lane <= host_addr[2:0];
            end
            if (ddr_pending && ddr_response) begin
                ddr_pending <= 0;
                if (ddr_from_host) begin
                    host_response <= 1;
                    host_error <= ddr_error;
                    host_ddr_result <= 1;
                    host_ddr_data <= ddr_rdata[{host_ddr_lane,3'b0} +:8];
                end
            end
            if (cache_resp && !cpu_reset) begin
                response <= 1;
                error <= cache_err;
                response_tcm <= 0;
                local_q <= cache_data;
            end
            if (timer_count == $clog2(TIMER_DIV)'(TIMER_DIV-1)) begin
                mtime <= mtime + 1'b1;
                timer_count <= 0;
            end else timer_count <= timer_count + 1'b1;
            if (uart_irq && !irq_claimed) irq_pending <= 1;
            if (result_delay != 0) begin
                result_delay <= result_delay - 1'b1;
                if (result_delay == 1) begin
                    result_perf <= perf;
                    result_valid <= 1;
                end
            end
            if (result_pop || cpu_reset) result_valid <= 0;
            if (cpu_reset) result_delay <= 0;
            if (cpu_reset) uart_pending <= 0;
            else if (uart_pending && uart_ready) begin
                uart_pending <= 0;
                response <= 1;
                error <= 0;
                response_tcm <= 0;
                local_q <= uart_lane ? {24'b0,uart_read,32'b0} : {56'b0,uart_read};
            end
            if (req && uart_select) begin
                uart_pending <= 1;
                uart_reg <= addr[4:2];
                uart_lane <= addr[2];
                uart_store <= store;
                uart_write <= addr[2] ? wdata[39:32] : wdata[7:0];
            end else if (req && !cpu_ddr) begin
                response <= 1;
                error <= 0;
                response_tcm <= tcm_select;
                local_q <= 0;
                if (rom_select && !store) local_q <= rom[addr[12:3]];
                else if (params_select && !store) begin
                    case (addr[11:3])
                        0: local_q <= boot_entry;
                        1: local_q <= dtb;
                        default: local_q <= 0;
                    endcase
                end else if (pmu_select) begin
                    if (store && addr[11:0] == 0) begin
                        result_code <= wdata[31:0];
                        result_delay <= 2'd2;
                    end else if (!store) begin
                        case (addr[11:3])
                            1: local_q <= perf[63:0];
                            2: local_q <= perf[127:64];
                            3: local_q <= perf[191:128];
                            4: local_q <= perf[255:192];
                            5: local_q <= perf[319:256];
                            default: local_q <= 0;
                        endcase
                    end
                end else if (clint_select) begin
                    case (addr[15:3])
                        0: begin
                            local_q <= {63'b0,msip};
                            if (store && mask[0]) msip <= wdata[0];
                        end
                        'h800: begin
                            local_q <= mtimecmp;
                            for (integer j=0;j<8;j=j+1)
                                if (store && mask[j]) mtimecmp[j*8 +:8] <= wdata[j*8 +:8];
                        end
                        'h17ff: begin
                            local_q <= mtime;
                            for (integer j=0;j<8;j=j+1)
                                if (store && mask[j]) mtime[j*8 +:8] <= wdata[j*8 +:8];
                        end
                        default: local_q <= 0;
                    endcase
                end else if (plic_select) begin
                    local_q <= addr[2] ? {plic_rdata,32'b0} : {32'b0,plic_rdata};
                    case (addr[25:0])
                        'h4: if (store && mask[4]) priority1 <= wdata[34:32];
                        'h2000: if (store && mask[0]) enable_m <= wdata[1];
                        'h2080: if (store && mask[0]) enable_s <= wdata[1];
                        'h200000: if (store && mask[0]) threshold_m <= wdata[2:0];
                        'h201000: if (store && mask[0]) threshold_s <= wdata[2:0];
                        'h200004,'h201004: begin
                            if (store && mask[4] && wdata[63:32] == 1) irq_claimed <= 0;
                            if (!store && plic_rdata == 1) begin
                                irq_pending <= 0;
                                irq_claimed <= 1;
                            end
                        end
                        default: begin end
                    endcase
                end else if (!tcm_select) error <= 1;
            end
        end
    end

    `ifndef SYNTHESIS
    always_ff @(posedge clk) if (!reset) begin
        assert (!(host_req && (req || response || uart_pending || ddr_pending)));
        assert (!host_req || cpu_idle);
    end
    `endif
endmodule
