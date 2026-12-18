`timescale 1ns/1ps
// =============================================================================
// Module  : glitch_filter
// Purpose : Synchronous N-stage consensus deglitch filter. Output updates on
//           the N-th consecutive identical sample (exact latency = STAGES clk).
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module glitch_filter #(
    parameter STAGES    = 3,
    parameter RESET_VAL = 1'b1
) (
    input  wire clk,
    input  wire rst_n,
    input  wire din,
    output reg  dout
);
    localparam RST_BIT = (RESET_VAL != 0) ? 1'b1 : 1'b0;

    reg  [STAGES-1:0] hist;
    wire [STAGES-1:0] hist_next = {hist[STAGES-2:0], din};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hist <= {STAGES{RST_BIT}};
            dout <= RST_BIT;
        end else begin
            hist <= hist_next;
            if (&hist_next) begin
                dout <= 1'b1;
            end else if (~|hist_next) begin
                dout <= 1'b0;
            end
        end
    end

endmodule
