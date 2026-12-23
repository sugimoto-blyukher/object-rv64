module uart16550 (
    input logic clk, reset, access_valid, write_valid,
    input logic [2:0] reg_addr,
    input logic [7:0] wdata,
    output logic [7:0] rdata,
    output logic ready, irq,
    input logic rx_push,
    input logic [7:0] rx_data,
    output logic [4:0] rx_space,
    output logic [4:0] tx_count,
    output logic [7:0] tx_data,
    input logic tx_pop
);
    logic [7:0] rx_mem [0:15], tx_mem [0:15];
    logic [4:0] rx_head, rx_tail, tx_head, tx_tail;
    logic [7:0] lcr, mcr, scratch, dll, dlm;
    logic [3:0] ier;
    logic fifo_enabled, thre_pending;
    wire [4:0] rx_count = rx_tail - rx_head;
    assign tx_count = tx_tail - tx_head;
    wire tx_full = tx_count == 16;
    wire rx_irq = ier[0] && rx_count != 0;
    wire tx_irq = ier[1] && thre_pending;
    wire write_thr = write_valid && reg_addr == 0 && !lcr[7];
    wire read_rbr = access_valid && !write_valid && reg_addr == 0 && !lcr[7];
    wire write_fcr = write_valid && reg_addr == 2;
    assign ready = !(write_thr && tx_full);
    assign rx_space = 5'd16 - rx_count;
    wire tx_valid = tx_count != 0;
    assign tx_data = tx_mem[tx_head[3:0]];
    assign irq = rx_irq || tx_irq;

    always_comb case (reg_addr)
        0: rdata = lcr[7] ? dll : rx_count == 0 ? 8'b0 : rx_mem[rx_head[3:0]];
        1: rdata = lcr[7] ? dlm : {4'b0,ier};
        2: rdata = {{2{fifo_enabled}},2'b0,rx_irq ? 4'h4 : tx_irq ? 4'h2 : 4'h1};
        3: rdata = lcr;
        4: rdata = mcr;
        5: rdata = {1'b0,tx_count == 0,tx_count == 0,4'b0,rx_count != 0};
        6: rdata = mcr[4] ? {mcr[3],mcr[2],mcr[0],mcr[1],4'b0} : 8'hb0;
        7: rdata = scratch;
    endcase

    always_ff @(posedge clk) begin
        if (reset) begin
            rx_head <= 0;
            rx_tail <= 0;
            tx_head <= 0;
            tx_tail <= 0;
            dll <= 1;
            dlm <= 0;
            ier <= 0;
            lcr <= 0;
            mcr <= 0;
            scratch <= 0;
            fifo_enabled <= 0;
            thre_pending <= 1;
        end else begin
            if (tx_pop && tx_valid) begin
                tx_head <= tx_head + 1'b1;
                if (tx_count == 1) thre_pending <= 1;
            end
            if (read_rbr && rx_count != 0) rx_head <= rx_head + 1'b1;
            if (rx_push && rx_space != 0) begin
                rx_mem[rx_tail[3:0]] <= rx_data;
                rx_tail <= rx_tail + 1'b1;
            end else if (write_thr && ready && mcr[4] && rx_space != 0) begin
                rx_mem[rx_tail[3:0]] <= wdata;
                rx_tail <= rx_tail + 1'b1;
            end
            if (access_valid && !write_valid && reg_addr == 2 && tx_irq && !rx_irq)
                thre_pending <= 0;
            if (write_thr && ready && !mcr[4]) begin
                tx_mem[tx_tail[3:0]] <= wdata;
                tx_tail <= tx_tail + 1'b1;
                thre_pending <= 0;
            end
            if (write_valid) case (reg_addr)
                0: if (lcr[7]) dll <= wdata;
                1: if (lcr[7]) dlm <= wdata;
                   else begin
                       ier <= wdata[3:0];
                       if (wdata[1] && !ier[1] && tx_count == 0) thre_pending <= 1;
                   end
                3: lcr <= wdata;
                4: mcr <= wdata & 8'h1f;
                7: scratch <= wdata;
                default: begin end
            endcase
            if (write_fcr) begin
                fifo_enabled <= wdata[0];
                if (wdata[1] || (fifo_enabled != wdata[0])) rx_head <= rx_tail;
                if (wdata[2] || (fifo_enabled != wdata[0])) begin
                    tx_head <= tx_tail;
                    thre_pending <= 1;
                end
            end
        end
    end
endmodule
