`timescale 1ns/1ps
// =============================================================================
// Module : do254_sync_ff
// Purpose: Multi-stage flip-flop synchronizer for asynchronous external inputs
//          and single-bit control signals. Attributes prevent SRL inference and
//          enforce adjacent slice placement for high MTBF.
// Requirements: REQ-COM-002
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module do254_sync_ff #(
    parameter integer WIDTH     = 1,
    parameter integer STAGES    = 2,
    parameter integer RESET_VAL = 0
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] din,
    output wire [WIDTH-1:0] dout
);
    localparam [WIDTH-1:0] RST_VEC = RESET_VAL ? {WIDTH{1'b1}} : {WIDTH{1'b0}};

    // synthesis translate_off
    initial begin
        if (WIDTH < 1)
            $fatal(1, "do254_sync_ff: WIDTH (%0d) must be >= 1", WIDTH);
        if (STAGES < 2)
            $fatal(1, "do254_sync_ff: STAGES (%0d) must be >= 2", STAGES);
    end
    // synthesis translate_on

    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
    reg [WIDTH-1:0] sync_pipe [0:STAGES-1];

    integer idx;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (idx = 0; idx < STAGES; idx = idx + 1)
                sync_pipe[idx] <= RST_VEC;
        end else begin
            sync_pipe[0] <= din;
            for (idx = 1; idx < STAGES; idx = idx + 1)
                sync_pipe[idx] <= sync_pipe[idx - 1];
        end
    end

    assign dout = sync_pipe[STAGES - 1];

endmodule
