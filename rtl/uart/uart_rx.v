`timescale 1ns/1ps
// =============================================================================
// Module : uart_rx
// Purpose: Safe-FSM UART receiver with 2-FF input synchronizer, 16x
//          oversampling 3-sample majority vote, false-start rejection, parity
//          and framing error detection, break detection, and SEU recovery.
// Requirements: REQ-UART-003, REQ-UART-004, REQ-UART-009
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_rx #(
    parameter integer SYNC_STAGES = 2
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       en,
    input  wire       tick_16x,
    input  wire [1:0] data_bits,    // 2'b00=5, 2'b01=6, 2'b10=7, 2'b11=8
    input  wire       parity_en,
    input  wire       parity_odd,

    input  wire       rxd,
    output reg        rx_valid,
    output reg  [7:0] rx_data,
    output reg        parity_err,
    output reg        frame_err,
    output reg        break_det,
    output wire       busy,
    output reg        fsm_err_pulse
);
    localparam [2:0] ST_IDLE       = 3'd0;
    localparam [2:0] ST_START      = 3'd1;
    localparam [2:0] ST_DATA       = 3'd2;
    localparam [2:0] ST_PARITY     = 3'd3;
    localparam [2:0] ST_STOP       = 3'd4;
    localparam [2:0] ST_BREAK_WAIT = 3'd5;
    // States 3'd6 and 3'd7 intentionally unused for SEU detection

    wire rxd_sync;
    do254_sync_ff #(
        .WIDTH     (1),
        .STAGES    (SYNC_STAGES),
        .RESET_VAL (1)
    ) u_rxd_sync (
        .clk   (clk),
        .rst_n (rst_n),
        .din   (rxd),
        .dout  (rxd_sync)
    );

    (* fsm_safe_state = "default_state" *)
    reg [2:0] state;
    reg       rxd_d;
    reg [3:0] os_cnt;
    reg [2:0] bit_cnt;
    reg [2:0] bit_limit;
    reg [7:0] shift_reg;
    reg [2:0] maj_samps;
    reg       par_fail;
    reg       zero_acc;

    wire maj_bit = (maj_samps[0] & maj_samps[1]) |
                   (maj_samps[1] & maj_samps[2]) |
                   (maj_samps[0] & maj_samps[2]);
    wire stop_maj = (maj_samps[0] & maj_samps[1]) |
                    (maj_samps[1] & rxd_sync)     |
                    (maj_samps[0] & rxd_sync);

    assign busy = (state != ST_IDLE);

    reg [1:0] frame_bits;
    reg frame_parity_en, frame_parity_odd;

    function [2:0] calc_bit_limit;
        input [1:0] db;
        begin
            case (db)
                2'b00:   calc_bit_limit = 3'd4;
                2'b01:   calc_bit_limit = 3'd5;
                2'b10:   calc_bit_limit = 3'd6;
                default: calc_bit_limit = 3'd7;
            endcase
        end
    endfunction

    function [7:0] align_rx_data;
        input [7:0] sh;
        input [1:0] db;
        begin
            case (db)
                2'b00:   align_rx_data = {3'b000, sh[7:3]};
                2'b01:   align_rx_data = {2'b00,  sh[7:2]};
                2'b10:   align_rx_data = {1'b0,   sh[7:1]};
                default: align_rx_data = sh;
            endcase
        end
    endfunction

    function calc_expected_parity;
        input [7:0] aligned;
        input [1:0] db;
        input       odd;
        reg         even_p;
        begin
            case (db)
                2'b00:   even_p = ^aligned[4:0];
                2'b01:   even_p = ^aligned[5:0];
                2'b10:   even_p = ^aligned[6:0];
                default: even_p = ^aligned[7:0];
            endcase
            calc_expected_parity = odd ? ~even_p : even_p;
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            rxd_d         <= 1'b1;
            os_cnt        <= 4'd0;
            bit_cnt       <= 3'd0;
            bit_limit     <= 3'd7;
            frame_bits <= 2'b11;
            frame_parity_en <= 1'b0;
            frame_parity_odd <= 1'b0;
            shift_reg     <= 8'd0;
            maj_samps     <= 3'b111;
            par_fail      <= 1'b0;
            zero_acc      <= 1'b0;
            rx_valid      <= 1'b0;
            rx_data       <= 8'd0;
            parity_err    <= 1'b0;
            frame_err     <= 1'b0;
            break_det     <= 1'b0;
            fsm_err_pulse <= 1'b0;
        end else begin
            rxd_d         <= rxd_sync;
            rx_valid      <= 1'b0;
            parity_err    <= 1'b0;
            frame_err     <= 1'b0;
            break_det     <= 1'b0;
            fsm_err_pulse <= 1'b0;

            case (state)
                ST_IDLE: begin
                    os_cnt   <= 4'd0;
                    bit_cnt  <= 3'd0;
                    par_fail <= 1'b0;
                    zero_acc <= 1'b0;
                    if (en && rxd_d && !rxd_sync) begin
                        bit_limit <= calc_bit_limit(data_bits);
                        frame_bits <= data_bits;
                        frame_parity_en <= parity_en;
                        frame_parity_odd <= parity_odd;
                        maj_samps <= 3'b111;
                        state     <= ST_START;
                    end
                end

                ST_START: begin
                    if (!en) begin
                        state <= ST_IDLE;
                    end else if (tick_16x) begin
                        if (os_cnt == 4'd7) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd9) maj_samps[2] <= rxd_sync;

                        if (os_cnt == 4'd15) begin
                            os_cnt    <= 4'd0;
                            bit_cnt   <= 3'd0;
                            shift_reg <= 8'd0;
                            if (maj_bit == 1'b0) begin
                                state <= ST_DATA;
                            end else begin
                                state <= ST_IDLE; // False start glitch rejected
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_DATA: begin
                    if (!en) begin
                        state <= ST_IDLE;
                    end else if (tick_16x) begin
                        if (os_cnt == 4'd7) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd9) maj_samps[2] <= rxd_sync;

                        if (os_cnt == 4'd15) begin
                            os_cnt    <= 4'd0;
                            shift_reg <= {maj_bit, shift_reg[7:1]};
                            zero_acc  <= zero_acc | maj_bit;
                            if (bit_cnt == bit_limit) begin
                                if (frame_parity_en)
                                    state <= ST_PARITY;
                                else
                                    state <= ST_STOP;
                            end else begin
                                bit_cnt <= bit_cnt + 3'd1;
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_PARITY: begin
                    if (!en) begin
                        state <= ST_IDLE;
                    end else if (tick_16x) begin
                        if (os_cnt == 4'd7) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd9) maj_samps[2] <= rxd_sync;

                        if (os_cnt == 4'd15) begin
                            os_cnt   <= 4'd0;
                            zero_acc <= zero_acc | maj_bit;
                            par_fail <= (maj_bit != calc_expected_parity(
                                            align_rx_data(shift_reg, frame_bits),
                                            frame_bits, frame_parity_odd));
                            state <= ST_STOP;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_STOP: begin
                    if (!en) begin
                        state <= ST_IDLE;
                    end else if (tick_16x) begin
                        if (os_cnt == 4'd7) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd9) begin
                            maj_samps[2] <= rxd_sync;
                            os_cnt       <= 4'd0;
                            if (stop_maj == 1'b1) begin
                                rx_data    <= align_rx_data(shift_reg, frame_bits);
                                rx_valid   <= 1'b1;
                                parity_err <= frame_parity_en & par_fail;
                                state      <= ST_IDLE;
                            end else if (!zero_acc) begin
                                // All zeros through start/data/(parity)/stop => line break
                                break_det <= 1'b1;
                                frame_err <= 1'b1;
                                state     <= ST_BREAK_WAIT;
                            end else begin
                                frame_err <= 1'b1;
                                state     <= ST_BREAK_WAIT;
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_BREAK_WAIT: begin
                    if (!en || rxd_sync)
                        state <= ST_IDLE;
                end

                default: begin
                    state         <= ST_IDLE;
                    os_cnt        <= 4'd0;
                    bit_cnt       <= 3'd0;
                    fsm_err_pulse <= 1'b1;
                end
            endcase
        end
    end

endmodule
