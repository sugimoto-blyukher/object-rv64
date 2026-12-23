module uart_phy #(
    parameter integer CLOCK_HZ = 100000000,
    parameter integer BAUD = 1000000
) (
    input logic clk, reset, rx,
    output logic tx,
    output logic rx_valid, rx_error,
    output logic [7:0] rx_data,
    input logic tx_valid,
    output logic tx_ready,
    input logic [7:0] tx_data
);
    localparam integer BIT_CLOCKS = (CLOCK_HZ + BAUD/2) / BAUD;
    localparam integer TIMER_BITS = $clog2(BIT_CLOCKS);
    localparam logic [TIMER_BITS-1:0] BIT_END = TIMER_BITS'(BIT_CLOCKS - 1);
    localparam logic [TIMER_BITS-1:0] HALF_BIT = TIMER_BITS'(BIT_CLOCKS/2 - 1);
    (* ASYNC_REG = "TRUE" *) logic sync_rx, sample_rx;
    logic [9:0] tx_shift;
    logic [3:0] tx_left, rx_bit;
    logic [TIMER_BITS-1:0] tx_timer, rx_timer;
    logic [7:0] rx_shift;
    logic receiving;

    assign tx_ready = tx_left == 0;
    assign tx = tx_shift[0];

    always_ff @(posedge clk) begin
        sync_rx <= rx;
        sample_rx <= sync_rx;
        rx_valid <= 0;
        rx_error <= 0;
        if (reset) begin
            tx_shift <= '1;
            tx_left <= 0;
            receiving <= 0;
        end else begin
            if (tx_ready) begin
                if (tx_valid) begin
                    tx_shift <= {1'b1, tx_data, 1'b0};
                    tx_left <= 10;
                    tx_timer <= BIT_END;
                end
            end else if (tx_timer == 0) begin
                tx_shift <= {1'b1, tx_shift[9:1]};
                tx_left <= tx_left - 1'b1;
                tx_timer <= BIT_END;
            end else tx_timer <= tx_timer - 1'b1;

            if (!receiving) begin
                if (!sample_rx) begin
                    receiving <= 1;
                    rx_bit <= 0;
                    rx_timer <= HALF_BIT;
                end
            end else if (rx_timer == 0) begin
                rx_timer <= BIT_END;
                rx_bit <= rx_bit + 1'b1;
                if (rx_bit == 0) begin
                    if (sample_rx) receiving <= 0;
                end else if (rx_bit == 9) begin
                    receiving <= 0;
                    rx_valid <= sample_rx;
                    rx_error <= !sample_rx;
                    rx_data <= rx_shift;
                end else rx_shift <= {sample_rx, rx_shift[7:1]};
            end else rx_timer <= rx_timer - 1'b1;
        end
    end
endmodule
