`timescale 1ns/1ps
// =============================================================================
// Module  : uart_baud_gen
// Purpose : Programmable 16x oversampling fractional baud-rate tick generator
//           using a preloaded 17-bit down-counter + 8-bit Bresenham residue
//           (1/256 step resolution) with immediate reload on baud change.
//           baud = f_clk / (16 * (baud_div + 1 + baud_frac / 256)).
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module uart_baud_gen (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire [15:0] baud_div,
    input  wire [7:0]  baud_frac,
    output reg         tick_16x
);
    wire [23:0] setting  = {baud_frac, baud_div};
    reg  [23:0] last_setting;
    reg  [16:0] cnt;
    reg  [7:0]  residue;
    wire [8:0]  frac_sum = {1'b0, residue} + {1'b0, baud_frac};
    wire [16:0] reload   = {1'b0, baud_div} + {16'd0, frac_sum[8]};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt          <= 17'd0;
            residue      <= 8'd0;
            last_setting <= 24'd0;
            tick_16x     <= 1'b0;
        end else if (!en || (setting != last_setting)) begin
            cnt          <= {1'b0, baud_div};
            residue      <= 8'd0;
            last_setting <= setting;
            tick_16x     <= 1'b0;
        end else if (cnt == 17'd0) begin
            cnt          <= reload;
            residue      <= frac_sum[7:0];
            tick_16x     <= 1'b1;
        end else begin
            cnt          <= cnt - 17'd1;
            tick_16x     <= 1'b0;
        end
    end

endmodule
