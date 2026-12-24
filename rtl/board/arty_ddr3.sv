module arty_ddr3 #(
    parameter integer BAUD = 1000000,
    parameter logic CPU_ENABLED = 1,
    parameter logic ENABLE_CACHES = 1,
    parameter integer ICACHE_SETS = 128,
    parameter integer ICACHE_WAYS = 1,
    parameter integer DCACHE_SETS = 128,
    parameter integer DCACHE_WAYS = 1
) (
    input wire i_clk, i_rst, rx,
    `ifdef DDR_HOST_12
    input wire i_clk12,
    `endif
    output wire tx,
    output wire [3:0] led,
    output wire ddr3_clk_p, ddr3_clk_n, ddr3_reset_n,
    output wire ddr3_cke, ddr3_cs_n, ddr3_ras_n, ddr3_cas_n, ddr3_we_n,
    output wire [13:0] ddr3_addr,
    output wire [2:0] ddr3_ba,
    inout wire [15:0] ddr3_dq,
    inout wire [1:0] ddr3_dqs_p, ddr3_dqs_n,
    output wire [1:0] ddr3_dm,
    output wire ddr3_odt
);
    wire input_clk, cpu_clk;
    wire controller_clk, phy_clk, ref_clk, phase_clk, clk_locked;
    IBUF oscillator_input (.I(i_clk),.O(input_clk));
    `ifdef DDR_HOST_12
    localparam integer CLOCK_HZ = 12000000;
    wire input_clk12;
    IBUF cpu_oscillator_input (.I(i_clk12),.O(input_clk12));
    BUFG cpu_clock_buffer (.I(input_clk12),.O(cpu_clk));
    `else
    localparam integer CLOCK_HZ = 100000000;
    BUFG cpu_clock_buffer (.I(input_clk),.O(cpu_clk));
    `endif
    wire cpu_reset, ddr_reset;
    (* ASYNC_REG = "TRUE" *) reg [3:0] cpu_rst = '1, phy_rst = '1;
    always @(posedge cpu_clk) cpu_rst <= i_rst ? 4'hf : {cpu_rst[2:0],1'b0};
    always @(posedge controller_clk) phy_rst <= !clk_locked ? 4'hf : {phy_rst[2:0],1'b0};
    assign cpu_reset = cpu_rst[3];
    assign ddr_reset = phy_rst[3];

    clk_wiz_0 clocks (.clk_out1(controller_clk),.clk_out2(phy_clk),
        .clk_out3(ref_clk),.clk_out4(phase_clk),.reset(cpu_reset),.locked(clk_locked),.clk_in1(input_clk));

    wire [31:0] debug;
    wire calibrated = debug[4:0] == 23;
    wire rx_valid, rx_error, tx_valid, tx_ready;
    wire [7:0] rx_data, tx_data;
    wire ddr_request, ddr_write, ddr_ready, ddr_response, ddr_error;
    wire [27:0] ddr_address;
    wire [63:0] ddr_wdata, ddr_rdata;
    wire [7:0] ddr_mask;
    wire wb_cyc, wb_stb, wb_we, wb_stall, wb_ack;
    wire [23:0] wb_addr;
    wire [127:0] wb_wdata, wb_rdata;
    wire [15:0] wb_sel;
    assign led = {ddr_ready,calibrated,clk_locked,!cpu_reset};

    uart_phy #(.CLOCK_HZ(CLOCK_HZ),.BAUD(BAUD)) transport (
        .clk(cpu_clk),.reset(cpu_reset),.rx,.tx,.rx_valid,.rx_error,.rx_data,.tx_valid,.tx_ready,.tx_data
    );
    soc #(.CLOCK_HZ(CLOCK_HZ),.HAS_DDR(1),.SUPERVISOR(1),.CPU_ENABLED(CPU_ENABLED),.ENABLE_CACHES(ENABLE_CACHES),
          .ICACHE_SETS(ICACHE_SETS),.ICACHE_WAYS(ICACHE_WAYS),
                       .DCACHE_SETS(DCACHE_SETS),.DCACHE_WAYS(DCACHE_WAYS)) system_on_chip (
        .clk(cpu_clk),.reset(cpu_reset),.rx_valid,.rx_error,.rx_data,.tx_ready,.tx_valid,.tx_data,
        .ddr_ready,.ddr_response,.ddr_error,.ddr_rdata,.ddr_request,.ddr_write,.ddr_address,.ddr_wdata,.ddr_mask,
        .trace_valid(),.trace_trap(),.trace_pc(),.trace_data(),.trace_insn(),.trace_rd(),
        .trace_privilege(),.trace_memory(),.trace_address(),.trace_store_data(),.trace_mask()
    );
    ddr_mailbox mailbox (
        .cpu_clk(cpu_clk),.reset(cpu_reset),.request(ddr_request),.write_valid(ddr_write),
        .byte_addr(ddr_address),.wdata(ddr_wdata),.mask(ddr_mask),.ready(ddr_ready),
        .response(ddr_response),.error(ddr_error),.rdata(ddr_rdata),
        .ddr_clk(controller_clk),.ddr_reset,.calibrated,
        .wb_cyc,.wb_stb,.wb_we,.wb_addr,.wb_wdata,.wb_sel,.wb_stall,.wb_ack,.wb_rdata
    );
    ddr3_top #(
        .ROW_BITS(14),.COL_BITS(10),.BA_BITS(3),.DQ_BITS(8),.LANES(2),
        .CONTROLLER_CLK_PERIOD(12),.DDR3_CLK_PERIOD(3),.ODELAY_SUPPORTED(0),
        .AUX_WIDTH(16),.WB2_ADDR_BITS(32),.WB2_DATA_BITS(32),.OPT_LOWPOWER(1),
        .OPT_BUS_ABORT(1),.MICRON_SIM(0),.TEST_DATAMASK(1)
    ) controller (
        .i_controller_clk(controller_clk),.i_ddr3_clk(phy_clk),.i_ref_clk(ref_clk),
        .i_ddr3_clk_90(phase_clk),.i_rst_n(!ddr_reset),
        .i_wb_cyc(wb_cyc),.i_wb_stb(wb_stb),.i_wb_we(wb_we),
        .i_wb_addr(wb_addr),.i_wb_data(wb_wdata),.i_wb_sel(wb_sel),.i_aux(16'b0),
        .o_wb_stall(wb_stall),.o_wb_ack(wb_ack),.o_wb_data(wb_rdata),.o_aux(),
        .i_wb2_cyc(1'b0),.i_wb2_stb(1'b0),.i_wb2_we(1'b0),
        .i_wb2_addr(32'b0),.i_wb2_data(32'b0),.i_wb2_sel(4'b0),
        .o_wb2_stall(),.o_wb2_ack(),.o_wb2_data(),.o_debug1(debug),
        .o_ddr3_clk_p(ddr3_clk_p),.o_ddr3_clk_n(ddr3_clk_n),.o_ddr3_reset_n(ddr3_reset_n),
        .o_ddr3_cke(ddr3_cke),.o_ddr3_cs_n(ddr3_cs_n),.o_ddr3_ras_n(ddr3_ras_n),
        .o_ddr3_cas_n(ddr3_cas_n),.o_ddr3_we_n(ddr3_we_n),.o_ddr3_addr(ddr3_addr),
        .o_ddr3_ba_addr(ddr3_ba),.io_ddr3_dq(ddr3_dq),.io_ddr3_dqs(ddr3_dqs_p),
        .io_ddr3_dqs_n(ddr3_dqs_n),.o_ddr3_dm(ddr3_dm),.o_ddr3_odt(ddr3_odt)
    );
endmodule
