`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : rst_sync
// Purpose : Asynchronous-assert, synchronous-deassert active-low reset bridge.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module rst_sync #(
    parameter STAGES = 2
) (
    input  wire clk,
    input  wire async_rst_n,
    output wire sync_rst_n
);
    `ATTR_ASYNC_REG
    reg [STAGES-1:0] rst_pipe;

    always @(posedge clk or negedge async_rst_n) begin
        if (!async_rst_n) begin
            rst_pipe <= {STAGES{1'b0}};
        end else begin
            rst_pipe <= {rst_pipe[STAGES-2:0], 1'b1};
        end
    end

    assign sync_rst_n = rst_pipe[STAGES-1];

endmodule
