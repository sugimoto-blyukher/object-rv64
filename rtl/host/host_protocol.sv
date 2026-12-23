module host_protocol #(
    parameter logic [31:0] CLOCK_HZ = 100000000,
    parameter logic [31:0] TCM_BYTES = 128 * 1024,
    parameter logic [31:0] DDR_BYTES = 0,
    parameter logic RUN_SUPPORTED = 1,
    parameter logic FRAME_BRAM = 0
) (
    input logic clk, reset,
    input logic incoming_valid, incoming_error,
    input logic [7:0] incoming_data,
    input logic tx_ready,
    output logic tx_valid,
    output logic [7:0] tx_data,

    input logic ddr_ready,
    output logic mem_valid, mem_write,
    output logic [31:0] mem_addr,
    output logic [7:0] mem_wdata,
    input logic mem_done, mem_error,
    input logic [7:0] mem_rdata,

    output logic cpu_reset, halt_request,
    input logic cpu_idle,
    input logic [63:0] cpu_pc,
    input logic [319:0] perf,
    output logic [63:0] entry, dtb,
    input logic [4:0] console_space,
    output logic console_push,
    output logic [7:0] console_in,
    input logic [4:0] console_count,
    input logic [7:0] console_out,
    output logic console_pop,
    input logic result_valid,
    input logic [31:0] result_code,
    input logic [319:0] result_perf,
    output logic result_pop
);
    localparam logic [7:0] ACK = 8'h80, NACK = 8'h81;
    localparam logic [1:0] HELD = 0, RUNNING = 1, HALTED = 2;
    typedef enum logic [4:0] {
        IDLE, CHECK, CRC_IN, COMPARE, DISPATCH, SAVE_REQ, CONTROL,
        MEM_START, MEM_WAIT, INJECT, HEADER, FILL, CRC_OUT, SAVE_REPLY,
        SCAN, SEND_CODE, SEND_DATA, SEND_END
    } phase_t;

    phase_t phase;
    logic [1:0] cpu_state;
    logic memory_changed;
    logic bad_frame, block_zero;
    logic [7:0] remaining;
    logic [10:0] rx_count, last_count, cursor, body_end, frame_end;
    logic [31:0] crc, halt_timer;
    logic [7:0] request_op, reply_op, error_code;
    logic [15:0] request_seq, last_seq, reply_seq;
    logic [15:0] payload_size;
    logic [10:0] reply_size, last_reply_size, work_length, work_index;
    logic last_valid, conflict, save_response;
    (* ram_style = FRAME_BRAM ? "block" : "auto" *)
    logic [7:0] rx_buf [0:2047], last_req [0:2047];
    (* ram_style = FRAME_BRAM ? "block" : "auto" *)
    logic [7:0] reply [0:2047], cached_reply [0:2047];
    logic [7:0] request_byte, previous_request_byte, reply_byte, previous_reply_byte;
    logic frame_access;
    logic [63:0] arg0, arg1;
    logic [319:0] counter_snapshot;
    logic [63:0] pc_snapshot;
    logic [31:0] exit_snapshot;
    logic [1:0] status_snapshot;
    logic ddr_snapshot;
    logic [10:0] block_start, block_end;
    logic [7:0] block_code;
    logic full_block;
    logic [10:0] rx_index, reply_index;
    logic [31:0] crc_next;
    logic [7:0] crc_byte;

    // Buffer inbound bytes while transmitting an asynchronous event or reply.
    logic [8:0] serial_rx [0:2047];
    logic [11:0] rx_head, rx_tail;
    logic rx_desync, rx_discard;
    wire rx_full = rx_tail - rx_head == 2048;
    wire rx_available = rx_head != rx_tail;
    wire rx_error = rx_desync || (rx_available && serial_rx[rx_head[10:0]][8]);
    wire rx_valid = rx_available && !rx_desync;
    wire [7:0] rx_data = serial_rx[rx_head[10:0]][7:0];
    always_ff @(posedge clk) begin
        if (reset) begin
            rx_head <= 0;
            rx_tail <= 0;
            rx_desync <= 0;
            rx_discard <= 0;
        end else if (rx_full && (incoming_valid || incoming_error)) begin
            rx_head <= rx_tail;
            rx_desync <= 1;
            rx_discard <= 1;
        end else begin
            if (phase == IDLE) begin
                if (rx_desync) rx_desync <= 0;
                else if (rx_available) rx_head <= rx_head + 1'b1;
            end
            if ((incoming_valid || incoming_error) &&
                (!rx_discard || (incoming_valid && incoming_data == 0))) begin
                serial_rx[rx_tail[10:0]] <= {incoming_error,incoming_data};
                rx_tail <= rx_tail + 1'b1;
                rx_discard <= 0;
            end
        end
    end

    function automatic [31:0] crc_update(input [31:0] previous, input [7:0] octet);
        reg [31:0] bits;
        begin
            bits = previous ^ {24'b0, octet};
            for (integer i = 0; i < 8; i = i+1)
                bits = (bits >> 1) ^ (bits[0] ? 32'hedb88320 : 32'b0);
            crc_update = bits;
        end
    endfunction

    function automatic logic fits(input [63:0] address, input [10:0] length,
                                  input [63:0] base, input [63:0] limit);
        fits = address >= base && address < limit && address + {53'b0, length} <= limit;
    endfunction

    wire [10:0] mem_length = request_op == 4 ? payload_size[10:0] - 11'd8 : arg1[10:0];
    wire tcm_range = fits(arg0, mem_length, 64'h20000000, (64'h20000000 + {32'b0,TCM_BYTES}));
    wire ddr_range = fits(arg0, mem_length, 64'h80000000, 64'h90000000);
    wire entry_tcm = fits(arg0, 11'd2, 64'h20000000, (64'h20000000 + {32'b0,TCM_BYTES}));
    wire entry_rom = fits(arg0, 11'd2, 64'h10000, 64'h12000);
    wire entry_ddr = fits(arg0, 11'd2, 64'h80000000, 64'h90000000);

    assign rx_index = (phase == MEM_START || phase == INJECT) ?
                      work_index + (phase == INJECT ? 11'd6 : 11'd14) : cursor;
    assign reply_index = phase == SEND_DATA ? work_index : cursor;
    assign crc_byte = phase == CRC_IN ? request_byte : reply_byte;
    assign crc_next = crc_update(crc, crc_byte);
    assign mem_valid = phase == MEM_START && frame_access;
    assign mem_write = request_op == 4;
    assign mem_wdata = request_byte;
    assign console_in = request_byte;
    assign console_push = phase == INJECT && frame_access;
    assign console_pop = phase == FILL && reply_op == 8'h90;
    assign tx_valid = phase == SEND_CODE || (phase == SEND_DATA && frame_access) || phase == SEND_END;
    assign tx_data = phase == SEND_CODE ? block_code :
                     phase == SEND_DATA ? reply_byte : 8'b0;

    generate if (FRAME_BRAM) begin: synchronous_frames
        logic read_complete;
        wire read_request = phase == CRC_IN || phase == COMPARE || phase == SAVE_REQ ||
                            (phase == MEM_START && mem_write) || phase == INJECT;
        wire read_previous_request = phase == COMPARE;
        wire read_reply = (phase == CRC_OUT && cursor < body_end) ||
                          (phase == SAVE_REPLY && save_response) ||
                          (phase == SCAN && cursor < frame_end) || phase == SEND_DATA;
        wire read_previous_reply = phase == SAVE_REPLY && !save_response;
        wire read_frame = read_request || read_reply || read_previous_reply;

        // The state and indices stay stable for one cycle while the memories
        // read. During transmit backpressure, keep the byte valid until accepted.
        assign frame_access = !read_frame || read_complete;
        always_ff @(posedge clk) begin
            if (reset) read_complete <= 0;
            else if (read_frame && !read_complete) read_complete <= 1;
            else if (phase != SEND_DATA || tx_ready) read_complete <= 0;

            if (read_request && !read_complete) request_byte <= rx_buf[rx_index];
            if (read_previous_request && !read_complete) previous_request_byte <= last_req[cursor];
            if (read_reply && !read_complete) reply_byte <= reply[reply_index];
            if (read_previous_reply && !read_complete) previous_reply_byte <= cached_reply[cursor];
        end
    end else begin: asynchronous_frames
        assign frame_access = 1;
        assign request_byte = rx_buf[rx_index];
        assign previous_request_byte = last_req[cursor];
        assign reply_byte = reply[reply_index];
        assign previous_reply_byte = cached_reply[cursor];
    end endgenerate

    task automatic prepare_reply(input [7:0] op, input [10:0] size, input logic cache);
        begin
            reply_op <= op;
            reply_size <= size;
            reply_seq <= request_seq;
            save_response <= cache;
            cursor <= 0;
            phase <= HEADER;
        end
    endtask

    task automatic accept(input [10:0] size);
        prepare_reply(ACK, size, 1'b1);
    endtask

    task automatic reject(input [7:0] reason, input logic cache);
        begin
            error_code <= reason;
            prepare_reply(NACK, 11'd2, cache);
        end
    endtask

    // One write port per frame store. A decoded byte or an implicit zero
    // arrives per UART octet, so the receive store needs no parallel writes.
    always_ff @(posedge clk) begin
        if (phase == IDLE && rx_valid && !rx_error && rx_data != 0 &&
            !bad_frame && rx_count < 1034) begin
            if (remaining != 0)
                rx_buf[rx_count] <= rx_data;
            else if (block_zero)
                rx_buf[rx_count] <= 0;
        end
        if (phase == SAVE_REQ && frame_access)
            last_req[cursor] <= request_byte;
        if (phase == SAVE_REPLY && save_response && frame_access)
            cached_reply[cursor] <= reply_byte;
    end

    logic reply_we;
    logic [10:0] reply_waddr;
    logic [7:0] reply_wdata;
    logic [10:0] field_index;
    always_comb begin
        reply_we = 1;
        reply_waddr = cursor;
        reply_wdata = 0;
        field_index = cursor - 11'd7;
        case (phase)
            HEADER: case (cursor)
                0: reply_wdata = 1;
                1: reply_wdata = reply_op;
                2: reply_wdata = reply_seq[7:0];
                3: reply_wdata = reply_seq[15:8];
                4: reply_wdata = reply_size[7:0];
                5: reply_wdata = {5'b0, reply_size[10:8]};
                default: reply_we = 0;
            endcase
            FILL: begin
                if (reply_op == NACK)
                    reply_wdata = cursor == 6 ? request_op : error_code;
                else if (reply_op == 8'h90)
                    reply_wdata = console_out;
                else if (reply_op == 8'h91) begin
                    if (cursor < 10) reply_wdata = exit_snapshot[{(cursor[1:0]-2'd2),3'b0} +: 8];
                    else reply_wdata = counter_snapshot[{(cursor[5:0]-6'd10),3'b0} +: 8];
                end else if (cursor == 6)
                    reply_wdata = request_op;
                else case (request_op)
                    2: case (field_index)
                        0,1,2,3: reply_wdata = CLOCK_HZ[{field_index[1:0],3'b0} +: 8];
                        4,5,6,7: reply_wdata = TCM_BYTES[{field_index[1:0],3'b0} +: 8];
                        8,9,10,11: reply_wdata = DDR_BYTES[{field_index[1:0],3'b0} +: 8];
                        12: reply_wdata = {6'b0,status_snapshot};
                        default: reply_wdata = {7'b0,ddr_snapshot};
                    endcase
                    8: if (field_index == 0) reply_wdata = {6'b0,status_snapshot};
                       else if (field_index >= 2) reply_wdata = pc_snapshot[{(cursor[2:0]-3'd1),3'b0} +: 8];
                    9: reply_wdata = counter_snapshot[{field_index[5:0],3'b0} +: 8];
                    5: reply_we = 0;
                    default: reply_wdata = 0;
                endcase
            end
            MEM_WAIT: begin
                reply_we = mem_done && !mem_error && !mem_write;
                reply_waddr = work_index + 11'd7;
                reply_wdata = mem_rdata;
            end
            CRC_OUT: begin
                reply_we = cursor >= body_end;
                reply_wdata = ~crc[7:0];
            end
            SAVE_REPLY: begin
                reply_we = !save_response;
                reply_wdata = previous_reply_byte;
            end
            default: reply_we = 0;
        endcase
    end
    always_ff @(posedge clk) if (reply_we && frame_access) reply[reply_waddr] <= reply_wdata;

    always_ff @(posedge clk) begin
        result_pop <= 0;
        if (reset) begin
            phase <= IDLE;
            rx_count <= 0;
            remaining <= 0;
            block_zero <= 0;
            bad_frame <= 0;
            last_valid <= 0;
            cpu_state <= HELD;
            cpu_reset <= 1;
            halt_request <= 0;
            memory_changed <= 0;
            entry <= 0;
            dtb <= 0;
        end else if (frame_access) case (phase)
            IDLE: begin
                if (rx_error) bad_frame <= 1;
                else if (rx_valid) begin
                    if (rx_data == 0) begin
                        if (!bad_frame && remaining == 0 && rx_count >= 10) begin
                            cursor <= 0;
                            crc <= '1;
                            arg0 <= 0;
                            arg1 <= 0;
                            body_end <= rx_count - 11'd4;
                            phase <= CRC_IN;
                        end else rx_count <= 0;
                        remaining <= 0;
                        block_zero <= 0;
                        bad_frame <= 0;
                    end else if (!bad_frame) begin
                        if (remaining != 0) begin
                            if (rx_count < 1034) rx_count <= rx_count + 1'b1;
                            else bad_frame <= 1;
                            remaining <= remaining - 1'b1;
                        end else begin
                            if (block_zero) begin
                                if (rx_count < 1034) rx_count <= rx_count + 1'b1;
                                else bad_frame <= 1;
                            end
                            block_zero <= rx_data != 255;
                            remaining <= rx_data - 1'b1;
                        end
                    end
                end else if (rx_count == 0 && remaining == 0 && !block_zero && !bad_frame &&
                             (console_count != 0 || result_valid)) begin
                    reply_seq <= '1;
                    save_response <= 0;
                    cursor <= 0;
                    if (console_count != 0) begin
                        reply_op <= 8'h90;
                        reply_size <= {6'b0,console_count};
                    end else begin
                        result_pop <= 1;
                        exit_snapshot <= result_code;
                        counter_snapshot <= result_perf;
                        reply_op <= 8'h91;
                        reply_size <= 44;
                    end
                    phase <= HEADER;
                end
            end
            CRC_IN: begin
                cursor <= cursor + 1'b1;
                if (cursor < body_end) crc <= crc_next;
                else crc <= crc >> 8;
                case (cursor)
                    0: if (crc_byte != 1) bad_frame <= 1;
                    1: request_op <= crc_byte;
                    2: request_seq[7:0] <= crc_byte;
                    3: request_seq[15:8] <= crc_byte;
                    4: payload_size[7:0] <= crc_byte;
                    5: payload_size[15:8] <= crc_byte;
                    default: begin
                        if (cursor < body_end && cursor < 14)
                            arg0[{(cursor[2:0]-3'd6),3'b0} +: 8] <= crc_byte;
                        if (cursor < body_end && cursor >= 14 && cursor < 22)
                            arg1[{(cursor[2:0]-3'd6),3'b0} +: 8] <= crc_byte;
                    end
                endcase
                if (cursor >= body_end && crc_byte != ~crc[7:0]) bad_frame <= 1;
                if (cursor == rx_count - 1'b1) phase <= CHECK;
            end
            CHECK: begin
                cursor <= 0;
                conflict <= 0;
                if (bad_frame || request_seq == 16'hffff) begin
                    phase <= IDLE;
                    rx_count <= 0;
                    bad_frame <= 0;
                end else if (last_valid && request_seq == last_seq) begin
                    if (rx_count != last_count) reject(7, 0);
                    else phase <= COMPARE;
                end else phase <= SAVE_REQ;
            end
            COMPARE: begin
                if (request_byte != previous_request_byte) conflict <= 1;
                cursor <= cursor + 1'b1;
                if (cursor == rx_count - 1'b1) begin
                    if (conflict || request_byte != previous_request_byte) reject(7, 0);
                    else begin
                        cursor <= 0;
                        save_response <= 0;
                        frame_end <= last_reply_size;
                        phase <= SAVE_REPLY;
                    end
                end
            end
            SAVE_REQ: begin
                cursor <= cursor + 1'b1;
                if (cursor == rx_count - 1'b1) begin
                    last_count <= rx_count;
                    last_seq <= request_seq;
                    phase <= DISPATCH;
                end
            end
            DISPATCH: begin
                work_index <= 0;
                status_snapshot <= cpu_state;
                ddr_snapshot <= ddr_ready;
                pc_snapshot <= cpu_pc;
                counter_snapshot <= perf;
                if (payload_size > 1024 || body_end != 11'd6 + payload_size[10:0])
                    reject(1, 1);
                else if ((request_op < 4 || request_op == 7 || request_op == 8 ||
                          request_op == 9 || request_op == 11) && payload_size != 0)
                    reject(1, 1);
                else case (request_op)
                    1: accept(1);
                    2: accept(15);
                    3: begin
                        cpu_reset <= 1;
                        halt_request <= 0;
                        memory_changed <= 0;
                        halt_timer <= 0;
                        phase <= CONTROL;
                    end
                    4,5: begin
                        if ((request_op == 4 && payload_size < 8) ||
                            (request_op == 5 && (payload_size != 10 || arg1 > 1023))) reject(1, 1);
                        else if (cpu_state == RUNNING) reject(3, 1);
                        else if (!tcm_range && !ddr_range) reject(2, 1);
                        else if (ddr_range && !ddr_ready) reject(6, 1);
                        else if (mem_length == 0) accept(1);
                        else begin
                            mem_addr <= arg0[31:0];
                            work_length <= mem_length;
                            if (request_op == 4) memory_changed <= 1;
                            phase <= MEM_START;
                        end
                    end
                    6: begin
                        if (!RUN_SUPPORTED) reject(4, 1);
                        else if (payload_size != 16) reject(1, 1);
                        else if (cpu_state != HELD) reject(3, 1);
                        else if (arg0[0] || !(entry_tcm || entry_rom || entry_ddr)) reject(2, 1);
                        else if (entry_ddr && !ddr_ready) reject(6, 1);
                        else begin
                            entry <= arg0;
                            dtb <= arg1;
                            cpu_reset <= 0;
                            cpu_state <= RUNNING;
                            memory_changed <= 0;
                            accept(1);
                        end
                    end
                    7: begin
                        if (cpu_state != RUNNING) reject(3, 1);
                        else begin
                            halt_request <= 1;
                            halt_timer <= 0;
                            phase <= CONTROL;
                        end
                    end
                    8: accept(11);
                    9: accept(41);
                    10: if (payload_size == 0) accept(1);
                        else if (payload_size > {11'b0, console_space}) reject(5, 1);
                        else begin
                            work_length <= payload_size[10:0];
                            phase <= INJECT;
                        end
                    11: if (cpu_state != HALTED || memory_changed) reject(3, 1);
                        else begin
                            halt_request <= 0;
                            cpu_state <= RUNNING;
                            accept(1);
                        end
                    default: reject(4, 1);
                endcase
            end
            CONTROL: begin
                halt_timer <= halt_timer + 1'b1;
                if (cpu_idle) begin
                    cpu_state <= cpu_reset ? HELD : HALTED;
                    accept(1);
                end else if (halt_timer == CLOCK_HZ/10) begin
                    cpu_reset <= 1;
                    halt_request <= 0;
                    memory_changed <= 0;
                end
            end
            MEM_START: phase <= MEM_WAIT;
            MEM_WAIT: if (mem_done) begin
                if (mem_error) reject(2, 1);
                else if (work_index + 1'b1 == work_length)
                    accept(mem_write ? 11'd1 : 11'd1 + work_length);
                else begin
                    mem_addr <= mem_addr + 1'b1;
                    work_index <= work_index + 1'b1;
                    phase <= MEM_START;
                end
            end
            INJECT: begin
                work_index <= work_index + 1'b1;
                if (work_index + 1'b1 == work_length) accept(1);
            end
            HEADER: begin
                cursor <= cursor + 1'b1;
                if (cursor == 5) begin
                    body_end <= reply_size + 11'd6;
                    frame_end <= reply_size + 11'd10;
                    phase <= FILL;
                end
            end
            FILL: begin
                cursor <= cursor + 1'b1;
                if (cursor + 1'b1 == body_end) begin
                    crc <= '1;
                    cursor <= 0;
                    phase <= CRC_OUT;
                end
            end
            CRC_OUT: begin
                cursor <= cursor + 1'b1;
                crc <= cursor < body_end ? crc_next : crc >> 8;
                if (cursor + 1'b1 == frame_end) begin
                    cursor <= 0;
                    block_start <= 0;
                    if (save_response) phase <= SAVE_REPLY;
                    else phase <= SCAN;
                end
            end
            SAVE_REPLY: begin
                cursor <= cursor + 1'b1;
                if (cursor + 1'b1 == frame_end) begin
                    if (save_response) begin
                        last_valid <= 1;
                        last_reply_size <= frame_end;
                    end
                    cursor <= 0;
                    block_start <= 0;
                    phase <= SCAN;
                end
            end
            SCAN: begin
                cursor <= cursor + 1'b1;
                if (cursor == frame_end || reply_byte == 0 || cursor - block_start == 254) begin
                    block_end <= cursor;
                    block_code <= 8'(cursor - block_start + 1'b1);
                    full_block <= cursor - block_start == 254;
                    work_index <= block_start;
                    phase <= SEND_CODE;
                end
            end
            SEND_CODE: if (tx_ready) begin
                if (work_index != block_end) phase <= SEND_DATA;
                else if (block_end == frame_end) phase <= SEND_END;
                else begin
                    cursor <= block_end + 1'b1;
                    block_start <= block_end + 1'b1;
                    phase <= SCAN;
                end
            end
            SEND_DATA: if (tx_ready) begin
                work_index <= work_index + 1'b1;
                if (work_index + 1'b1 == block_end) begin
                    if (block_end == frame_end && !full_block) phase <= SEND_END;
                    else begin
                        cursor <= block_end + {10'b0,!full_block};
                        block_start <= block_end + {10'b0,!full_block};
                        phase <= SCAN;
                    end
                end
            end
            SEND_END: if (tx_ready) begin
                rx_count <= 0;
                phase <= IDLE;
            end
            default: phase <= IDLE;
        endcase
    end
endmodule
