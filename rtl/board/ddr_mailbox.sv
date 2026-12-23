// One outstanding transfer. Payload registers stay stable until the matching
// synchronized completion toggle crosses back. A CPU reset does not reach here.
module ddr_mailbox (
    input logic cpu_clk, reset,
    input logic request, write_valid,
    input logic [27:0] byte_addr,
    input logic [63:0] wdata,
    input logic [7:0] mask,
    output logic ready, response, error,
    output logic [63:0] rdata,
    input logic ddr_clk, ddr_reset, calibrated,
    output logic wb_cyc, wb_stb, wb_we,
    output logic [23:0] wb_addr,
    output logic [127:0] wb_wdata,
    output logic [15:0] wb_sel,
    input logic wb_stall, wb_ack,
    input logic [127:0] wb_rdata
);
    logic request_toggle, complete_toggle, accepting;
    logic [27:0] saved_addr;
    logic [63:0] saved_wdata;
    logic [7:0] saved_mask;
    logic saved_write;
    (* ASYNC_REG = "TRUE" *) logic cal_meta, cal_sync, ack_meta, ack_sync;
    (* ASYNC_REG = "TRUE" *) logic req_meta, req_sync;
    logic answer_error;
    logic [63:0] answer_data;
    logic [21:0] timeout;
    typedef enum logic [1:0] {WAIT_REQ, SEND, WAIT_ACK, FAILED} wb_phase_t;
    wb_phase_t phase;
    assign ready = cal_sync && !accepting;
    assign wb_cyc = phase == SEND || phase == WAIT_ACK;
    assign wb_stb = phase == SEND;
    always_ff @(posedge cpu_clk) begin
        cal_meta <= calibrated;
        cal_sync <= cal_meta;
        ack_meta <= complete_toggle;
        ack_sync <= ack_meta;
        response <= 0;
        if (reset) begin
            request_toggle <= 0;
            accepting <= 0;
        end else if (accepting && ack_sync == request_toggle) begin
            accepting <= 0;
            response <= 1;
            error <= answer_error;
            rdata <= answer_data;
        end else if (request && !accepting) begin
            if (cal_sync) begin
                saved_addr <= byte_addr;
                saved_wdata <= wdata;
                saved_mask <= mask;
                saved_write <= write_valid;
                request_toggle <= !request_toggle;
                accepting <= 1;
            end else begin
                response <= 1;
                error <= 1;
            end
        end
    end

    always_ff @(posedge ddr_clk) begin
        req_meta <= request_toggle;
        req_sync <= req_meta;
        if (ddr_reset) begin
            complete_toggle <= 0;
            phase <= WAIT_REQ;
        end else case (phase)
            WAIT_REQ: if (req_sync != complete_toggle) begin
                wb_addr <= saved_addr[27:4];
                wb_wdata <= {saved_wdata,saved_wdata};
                wb_sel <= saved_addr[3] ? {saved_mask,8'b0} : {8'b0,saved_mask};
                wb_we <= saved_write;
                timeout <= 0;
                answer_error <= 0;
                phase <= SEND;
            end
            SEND, WAIT_ACK: begin
                timeout <= timeout + 1'b1;
                if (wb_ack) begin
                    answer_data <= saved_addr[3] ? wb_rdata[127:64] : wb_rdata[63:0];
                    complete_toggle <= req_sync;
                    phase <= WAIT_REQ;
                end else if (&timeout) begin
                    answer_error <= 1;
                    complete_toggle <= req_sync;
                    phase <= FAILED;
                end else if (phase == SEND && !wb_stall) phase <= WAIT_ACK;
            end
            FAILED: if (req_sync != complete_toggle) complete_toggle <= req_sync;
            default: phase <= WAIT_REQ;
        endcase
    end
endmodule
