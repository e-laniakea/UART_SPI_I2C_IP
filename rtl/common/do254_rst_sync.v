`timescale 1ns/1ps
// =============================================================================
// Module : do254_rst_sync
// Purpose: Asynchronous-assert, synchronous-deassert active-low reset bridge.
//          Holds rst_busy high until all STAGES release synchronously on clk.
// Requirements: REQ-COM-001
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module do254_rst_sync #(
    parameter integer STAGES = 2
) (
    input  wire clk,
    input  wire async_rst_n,
    output wire sync_rst_n,
    output wire rst_busy
);
    // synthesis translate_off
    initial begin
        if (STAGES < 2)
            $fatal(1, "do254_rst_sync: STAGES (%0d) must be >= 2", STAGES);
    end
    // synthesis translate_on

    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
    reg [STAGES-1:0] rst_pipe;

    always @(posedge clk or negedge async_rst_n) begin
        if (!async_rst_n)
            rst_pipe <= {STAGES{1'b0}};
        else
            rst_pipe <= {rst_pipe[STAGES-2:0], 1'b1};
    end

    assign sync_rst_n = rst_pipe[STAGES - 1];
    assign rst_busy   = ~sync_rst_n;

endmodule
