`timescale 1ns/1ps
// =============================================================================
// Module : uart_baud_gen
// Purpose: Programmable 16x oversampling baud-rate tick generator. Generates a
//          single-clock synchronous enable pulse (tick_16x) without derived or
//          gated clocks. baud = f_clk / (16 * (D + 1 + F/256)).
// Requirements: REQ-UART-001
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_baud_gen #(
    parameter integer FRACTIONAL = 0  // opt in to {F[7:0], D[15:0]}
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire [15+8*FRACTIONAL:0] baud_div,
    output reg         tick_16x
);
    // Bresenham divider. The carry extends *this* interval by one
    // clock. Use 17 bits even at D=65535. F=0 preserves legacy timing.
    wire [23:0] setting = baud_div;
    reg  [23:0] last_div;
    reg  [16:0] cnt;
    reg  [7:0] residue;
    wire [8:0] sum = {1'b0,residue} + {1'b0,setting[23:16]};
    wire [16:0] limit = {1'b0,setting[15:0]} + sum[8];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt <= 0;
            residue <= 0;
            last_div <= 0;
            tick_16x <= 0;
        end else if (!en || setting != last_div) begin
            cnt <= 0;
            residue <= 0;
            last_div <= setting;
            tick_16x <= 0;
        end else if (cnt >= limit) begin
            cnt <= 0;
            residue <= sum[7:0];
            tick_16x <= 1'b1;
        end else begin
            cnt <= cnt + 1'b1;
            tick_16x <= 0;
        end
    end
endmodule
