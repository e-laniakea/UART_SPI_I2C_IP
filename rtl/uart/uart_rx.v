`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : uart_rx
// Purpose : Lean, clean UART receiver with 16x oversampling, 3-sample center
//           majority vote, early false-start rejection (zero dead code),
//           parity/framing/break detection, and +/-4% baud tolerance.
//           Expects rxd_sync already synchronized to clk.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module uart_rx (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       en,
    input  wire       tick_16x,
    input  wire [1:0] data_bits,    // 2'b00=5, 2'b01=6, 2'b10=7, 2'b11=8
    input  wire       parity_en,
    input  wire       parity_odd,

    input  wire       rxd_sync,
    output reg        rx_valid,
    output reg  [7:0] rx_data,
    output reg        parity_err,
    output reg        frame_err,
    output reg        break_det,
    output wire       busy,
    output reg        fsm_err_p
);
    localparam [5:0] ST_IDLE       = 6'b00_0001;
    localparam [5:0] ST_START      = 6'b00_0010;
    localparam [5:0] ST_DATA       = 6'b00_0100;
    localparam [5:0] ST_PARITY     = 6'b00_1000;
    localparam [5:0] ST_STOP       = 6'b01_0000;
    localparam [5:0] ST_BREAK_WAIT = 6'b10_0000;

    `ATTR_FSM_SAFE
    reg [5:0] state;
    reg       rxd_d;
    reg [3:0] os_cnt;
    reg [2:0] bit_cnt;
    reg [1:0] frame_bits;
    reg       frame_par_en;
    reg       frame_par_odd;
    reg [7:0] shift_reg;
    reg [2:0] maj_samps;
    reg       par_fail;
    reg       any_one;

    wire maj_bit  = (maj_samps[0] & maj_samps[1]) |
                    (maj_samps[1] & maj_samps[2]) |
                    (maj_samps[0] & maj_samps[2]);
    wire live_maj = (maj_samps[0] & maj_samps[1]) |
                    (maj_samps[1] & rxd_sync)     |
                    (maj_samps[0] & rxd_sync);

    assign busy = (state != ST_IDLE);

    wire rx_active_valid = (state == ST_START) || (state == ST_DATA) ||
                           (state == ST_PARITY) || (state == ST_STOP) ||
                           (state == ST_BREAK_WAIT);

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
            frame_bits    <= 2'b11;
            frame_par_en  <= 1'b0;
            frame_par_odd <= 1'b0;
            shift_reg     <= 8'd0;
            maj_samps     <= 3'b111;
            par_fail      <= 1'b0;
            any_one       <= 1'b0;
            rx_valid      <= 1'b0;
            rx_data       <= 8'd0;
            parity_err    <= 1'b0;
            frame_err     <= 1'b0;
            break_det     <= 1'b0;
            fsm_err_p     <= 1'b0;
        end else begin
            rxd_d      <= rxd_sync;
            rx_valid   <= 1'b0;
            parity_err <= 1'b0;
            frame_err  <= 1'b0;
            break_det  <= 1'b0;
            fsm_err_p  <= 1'b0;

            if (!en && rx_active_valid) begin
                state  <= ST_IDLE;
                os_cnt <= 4'd0;
            end else case (state)
                ST_IDLE: begin
                    os_cnt   <= 4'd0;
                    par_fail <= 1'b0;
                    any_one  <= 1'b0;
                    if (en && rxd_d && !rxd_sync) begin
                        bit_cnt       <= calc_bit_limit(data_bits);
                        frame_bits    <= data_bits;
                        frame_par_en  <= parity_en;
                        frame_par_odd <= parity_odd;
                        maj_samps     <= 3'b111;
                        state         <= ST_START;
                    end
                end

                // Center majority vote on ticks 6, 7, 8; abort immediately if 2 highs
                ST_START: begin
                    if (tick_16x) begin
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

                        if ((os_cnt == 4'd7 && maj_samps[0] && rxd_sync) ||
                            (os_cnt == 4'd8 && live_maj)) begin
                            os_cnt <= 4'd0;
                            state  <= ST_IDLE;
                        end else if (os_cnt == 4'd15) begin
                            os_cnt    <= 4'd0;
                            shift_reg <= 8'd0;
                            state     <= ST_DATA;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_DATA: begin
                    if (tick_16x) begin
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

                        if (os_cnt == 4'd15) begin
                            os_cnt    <= 4'd0;
                            shift_reg <= {maj_bit, shift_reg[7:1]};
                            any_one   <= any_one | maj_bit;
                            if (bit_cnt == 3'd0) begin
                                state <= frame_par_en ? ST_PARITY : ST_STOP;
                            end else begin
                                bit_cnt <= bit_cnt - 3'd1;
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_PARITY: begin
                    if (tick_16x) begin
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

                        if (os_cnt == 4'd15) begin
                            os_cnt   <= 4'd0;
                            any_one  <= any_one | maj_bit;
                            par_fail <= (maj_bit != calc_expected_parity(
                                            align_rx_data(shift_reg, frame_bits),
                                            frame_bits, frame_par_odd));
                            state    <= ST_STOP;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_STOP: begin
                    if (tick_16x) begin
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) begin
                            os_cnt <= 4'd0;
                            if (!live_maj) begin
                                frame_err <= 1'b1;
                                break_det <= !any_one;
                                state     <= ST_BREAK_WAIT;
                            end else begin
                                rx_data    <= align_rx_data(shift_reg, frame_bits);
                                rx_valid   <= 1'b1;
                                parity_err <= frame_par_en & par_fail;
                                state      <= ST_IDLE;
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_BREAK_WAIT: begin
                    if (rxd_sync) begin
                        state <= ST_IDLE;
                    end
                end

                default: begin
                    fsm_err_p <= 1'b1;
                    state     <= ST_IDLE;
                    os_cnt    <= 4'd0;
                end
            endcase
        end
    end

endmodule
