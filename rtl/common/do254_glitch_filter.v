`timescale 1ns/1ps
// =============================================================================
// Module : do254_glitch_filter
// Purpose: Synchronous N-stage consensus deglitch filter. Filtered output
//          changes state only when all STAGES consecutive samples match.
// Requirements: REQ-COM-003
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module do254_glitch_filter #(
    parameter integer STAGES    = 3,
    parameter integer RESET_VAL = 1
) (
    input  wire clk,
    input  wire rst_n,
    input  wire din,
    output reg  dout
);
    localparam RST_BIT = RESET_VAL ? 1'b1 : 1'b0;

    // synthesis translate_off
    initial begin
        if (STAGES < 2)
            $fatal(1, "do254_glitch_filter: STAGES (%0d) must be >= 2", STAGES);
    end
    // synthesis translate_on

    reg [STAGES-1:0] hist;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hist <= {STAGES{RST_BIT}};
            dout <= RST_BIT;
        end else begin
            hist <= {hist[STAGES-2:0], din};
            if (&hist)
                dout <= 1'b1;
            else if (~|hist)
                dout <= 1'b0;
        end
    end

endmodule
