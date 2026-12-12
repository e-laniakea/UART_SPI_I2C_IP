`timescale 1ns/1ps
// =============================================================================
// Module : uart_tx
// Purpose: Safe-FSM UART transmitter with 16x baud tick, configurable data
//          width (5/6/7/8 bits), optional even/odd parity, 1/2 stop bits,
//          registered serial output, and SEU fault recovery.
// Requirements: REQ-UART-002, REQ-UART-009
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_tx (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       en,
    input  wire       tick_16x,
    input  wire [1:0] data_bits,    // 2'b00=5, 2'b01=6, 2'b10=7, 2'b11=8
    input  wire       parity_en,
    input  wire       parity_odd,
    input  wire       stop_bits,    // 0=1 stop bit, 1=2 stop bits

    input  wire       tx_start,
    input  wire [7:0] tx_data,
    output reg        tx_pop,
    output reg        txd,
    output wire       busy,
    output reg        fsm_err_pulse
);
    localparam [5:0] ST_IDLE        = 6'b000001;
    localparam [5:0] ST_START       = 6'b000010;
    localparam [5:0] ST_DATA        = 6'b000100;
    localparam [5:0] ST_PARITY      = 6'b001000;
    localparam [5:0] ST_STOP1       = 6'b010000;
    localparam [5:0] ST_STOP2       = 6'b100000;

    // Explicit distance-two encoding. The default branch flags and recovers.
    (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
    reg [5:0] state;
    reg [3:0] os_cnt;
    reg [2:0] bit_cnt;
    reg [2:0] bit_limit;
    reg [7:0] shift_reg;
    reg       parity_bit;
    reg       cfg_par_en;
    reg       cfg_stop2;

    assign busy = (state != ST_IDLE);
    wire last_stop = (os_cnt == 4'd15) &&
                     ((state == ST_STOP2) || ((state == ST_STOP1) && !cfg_stop2));
    wire load_frame = en && tx_start && tick_16x && ((state == ST_IDLE) || last_stop);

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

    function calc_parity;
        input [7:0] d;
        input [1:0] db;
        input       odd;
        reg         even_p;
        begin
            case (db)
                2'b00:   even_p = ^d[4:0];
                2'b01:   even_p = ^d[5:0];
                2'b10:   even_p = ^d[6:0];
                default: even_p = ^d[7:0];
            endcase
            calc_parity = odd ? ~even_p : even_p;
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            os_cnt        <= 4'd0;
            bit_cnt       <= 3'd0;
            bit_limit     <= 3'd7;
            shift_reg     <= 8'd0;
            parity_bit    <= 1'b0;
            cfg_par_en    <= 1'b0;
            cfg_stop2     <= 1'b0;
            tx_pop        <= 1'b0;
            txd           <= 1'b1;
            fsm_err_pulse <= 1'b0;
        end else begin
            tx_pop        <= 1'b0;
            fsm_err_pulse <= 1'b0;

            case (state)
                ST_IDLE: begin
                    txd     <= 1'b1;
                    os_cnt  <= 4'd0;
                    bit_cnt <= 3'd0;
                end

                ST_START: begin
                    txd <= 1'b0;
                    if (tick_16x) begin
                        if (os_cnt == 4'd15) begin
                            os_cnt  <= 4'd0;
                            bit_cnt <= 3'd0;
                            txd     <= shift_reg[0];
                            state   <= ST_DATA;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_DATA: begin
                    txd <= shift_reg[0];
                    if (tick_16x) begin
                        if (os_cnt == 4'd15) begin
                            os_cnt <= 4'd0;
                            if (bit_cnt == bit_limit) begin
                                if (cfg_par_en) begin
                                    txd   <= parity_bit;
                                    state <= ST_PARITY;
                                end else begin
                                    txd   <= 1'b1;
                                    state <= ST_STOP1;
                                end
                            end else begin
                                shift_reg <= {1'b0, shift_reg[7:1]};
                                bit_cnt   <= bit_cnt + 3'd1;
                                txd       <= shift_reg[1];
                            end
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_PARITY: begin
                    txd <= parity_bit;
                    if (tick_16x) begin
                        if (os_cnt == 4'd15) begin
                            os_cnt <= 4'd0;
                            txd    <= 1'b1;
                            state  <= ST_STOP1;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                ST_STOP1, ST_STOP2: begin
                    txd <= 1'b1;
                    if (tick_16x) begin
                        if (os_cnt == 4'd15) begin
                            os_cnt <= 4'd0;
                            state  <= last_stop ? ST_IDLE : ST_STOP2;
                        end else begin
                            os_cnt <= os_cnt + 4'd1;
                        end
                    end
                end

                default: begin
                    state         <= ST_IDLE;
                    os_cnt        <= 4'd0;
                    bit_cnt       <= 3'd0;
                    txd           <= 1'b1;
                    fsm_err_pulse <= 1'b1;
                end
            endcase

            // Initial and back-to-back frames share the same load edge.
            if (load_frame) begin
                shift_reg  <= tx_data;
                bit_limit  <= calc_bit_limit(data_bits);
                parity_bit <= calc_parity(tx_data, data_bits, parity_odd);
                cfg_par_en <= parity_en;
                cfg_stop2  <= stop_bits;
                tx_pop     <= 1'b1;
                txd        <= 1'b0;
                state      <= ST_START;
            end
        end
    end

endmodule
