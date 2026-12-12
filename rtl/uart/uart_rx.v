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
    parameter integer SYNC_STAGES = 2,
    parameter integer RXD_SYNCED = 0,  // uart_core synchronizes before the BIT mux
    parameter integer EXTENDED = 0     // data_bits[2] enables second stop check
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       en,
    input  wire       tick_16x,
    input  wire [1+EXTENDED:0] data_bits,    // 2'b00=5, 2'b01=6, 2'b10=7, 2'b11=8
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
    localparam [5:0] ST_IDLE        = 6'b000001;
    localparam [5:0] ST_START       = 6'b000010;
    localparam [5:0] ST_DATA        = 6'b000100;
    localparam [5:0] ST_PARITY      = 6'b001000;
    localparam [5:0] ST_STOP        = 6'b010000;
    localparam [5:0] ST_BREAK_WAIT  = 6'b100000;

    wire rxd_sync;
    generate
        if (RXD_SYNCED) begin : g_synced
            assign rxd_sync = rxd;
        end else begin : g_async
            do254_sync_ff #(
                .WIDTH (1), .STAGES (SYNC_STAGES), .RESET_VAL (1)
            ) u_rxd_sync (
                .clk (clk), .rst_n (rst_n), .din (rxd), .dout (rxd_sync)
            );
        end
    endgenerate

    // Explicit distance-two encoding. The default branch flags and recovers.
    (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
    reg [5:0] state;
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
    wire [2:0] format_cfg = data_bits;
    reg need_second, second;
    // Retain the timing of a candidate following start in place of
    // stop 2. A short glitch still has to fail the majority vote.
    reg [3:0] restart_age;
    reg [4:0] candidate_cfg;
    wire [4:0] live_cfg = {parity_odd,parity_en,format_cfg};
    wire [4:0] restart_cfg = rxd_d ? live_cfg : candidate_cfg;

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
            need_second <= 0;
            second <= 0;
            restart_age <= 0;
            candidate_cfg <= 0;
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
                        bit_limit <= calc_bit_limit(data_bits[1:0]);
                        frame_bits <= data_bits[1:0];
                        need_second <= format_cfg[2];
                        second <= 0;
                        restart_age <= 0;
                        frame_parity_en <= parity_en;
                        frame_parity_odd <= parity_odd;
                        maj_samps <= 3'b111;
                        state     <= ST_START;
                    end
                end

                // The first tick after the falling edge is count 0.
                // Samples at 6/7/8 center the vote near 8/16 of a bit.
                ST_START: begin
                    if (!en) begin
                        state <= ST_IDLE;
                    end else if (tick_16x) begin
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

                        // Reject an impossible start as soon as the high vote
                        // is decisive. Waiting until tick 16 would hide the
                        // next true falling edge after an idle-line spike.
                        // stop_maj includes the live third sample.
                        if ((os_cnt == 4'd7 && maj_samps[0] && rxd_sync) ||
                            (os_cnt == 4'd8 && stop_maj)) begin
                            state  <= ST_IDLE;
                            os_cnt <= 4'd0;
                        end else if (os_cnt == 4'd15) begin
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
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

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
                        if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                        if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                        if (os_cnt == 4'd8) maj_samps[2] <= rxd_sync;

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
                    end else begin
                        if (second && rxd_d && !rxd_sync) begin
                            restart_age <= 0;
                            candidate_cfg <= live_cfg;
                        end else if (second && tick_16x && !rxd_sync)
                            restart_age <= restart_age + 1'b1;
                        if (tick_16x) begin
                            os_cnt <= os_cnt + 1'b1;
                            if (os_cnt == 4'd6) maj_samps[0] <= rxd_sync;
                            if (os_cnt == 4'd7) maj_samps[1] <= rxd_sync;
                            if (os_cnt == 4'd8) begin
                                maj_samps[2] <= rxd_sync;
                                if (!stop_maj) begin
                                    frame_err <= 1'b1;
                                    if (!second) begin
                                        break_det <= !zero_acc;
                                        state <= ST_BREAK_WAIT;
                                    end else if (!rxd_sync) begin
                                        // The missing stop was a possible start.
                                        // Re-lock to its original edge, discard
                                        // the truncated frame and recheck start.
                                        bit_limit <= calc_bit_limit(restart_cfg[1:0]);
                                        frame_bits <= restart_cfg[1:0];
                                        need_second <= restart_cfg[2];
                                        frame_parity_en <= restart_cfg[3];
                                        frame_parity_odd <= restart_cfg[4];
                                        bit_cnt <= 0;
                                        par_fail <= 0;
                                        zero_acc <= 0;
                                        second <= 0;
                                        restart_age <= 0;
                                        os_cnt <= rxd_d ? 0 : restart_age + 1'b1;
                                        state <= ST_START;
                                    end else state <= ST_IDLE;
                                end else if (need_second && !second) begin
                                    second <= 1'b1;
                                    restart_age <= 0;
                                end else begin
                                    rx_data <= align_rx_data(shift_reg, frame_bits);
                                    rx_valid <= 1'b1;
                                    parity_err <= frame_parity_en & par_fail;
                                    state <= ST_IDLE;
                                end
                            end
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
