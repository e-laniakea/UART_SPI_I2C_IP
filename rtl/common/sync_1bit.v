`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : sync_1bit
// Purpose : Multi-stage flip-flop synchronizer strictly for single-bit
//           asynchronous inputs. Do NOT replicate independently for multi-bit
//           buses without Gray coding or handshake synchronization.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module sync_1bit #(
    parameter STAGES    = 2,
    parameter RESET_VAL = 1'b0
) (
    input  wire clk,
    input  wire rst_n,
    input  wire din,
    output wire dout
);
    localparam RST_BIT = (RESET_VAL != 0) ? 1'b1 : 1'b0;

    `ATTR_ASYNC_REG
    reg [STAGES-1:0] sync_pipe;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync_pipe <= {STAGES{RST_BIT}};
        end else begin
            sync_pipe <= {sync_pipe[STAGES-2:0], din};
        end
    end

    assign dout = sync_pipe[STAGES-1];

endmodule
