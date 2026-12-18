`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : sync_fifo
// Purpose : Synchronous single-clock FWFT FIFO with registered head output
//           (breaks distributed RAM -> FSM/APB combinational critical path).
//           Depth = 2^ADDR_W. Flush takes priority over read/write.
//           overflow / underflow are same-cycle combinational flags so CSR
//           sticky registers capture them on the exact transaction edge.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module sync_fifo #(
    parameter DATA_WIDTH          = 8,
    parameter ADDR_W              = 4,
    parameter ALMOST_FULL_THRESH  = (1 << ADDR_W) - 2,
    parameter ALMOST_EMPTY_THRESH = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  flush,

    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] din,
    input  wire                  rd_en,
    output reg  [DATA_WIDTH-1:0] dout,

    output wire                  full,
    output wire                  empty,
    output wire                  almost_full,
    output wire                  almost_empty,
    output wire                  overflow,
    output wire                  underflow,
    output reg  [ADDR_W:0]       count
);
    localparam DEPTH = (1 << ADDR_W);
    localparam [ADDR_W:0] DEPTH_U  = DEPTH;
    localparam [ADDR_W:0] AF_TH_U  = ALMOST_FULL_THRESH;
    localparam [ADDR_W:0] AE_TH_U  = ALMOST_EMPTY_THRESH;
    localparam [ADDR_W:0] CNT_ZERO = {(ADDR_W+1){1'b0}};
    localparam [ADDR_W:0] CNT_ONE  = {{ADDR_W{1'b0}}, 1'b1};
    localparam [ADDR_W-1:0] PTR_ZERO = {ADDR_W{1'b0}};
    localparam [ADDR_W-1:0] PTR_ONE  = {{(ADDR_W-1){1'b0}}, 1'b1};

    `ATTR_RAM_DIST
    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    reg  [ADDR_W-1:0] wptr;
    reg  [ADDR_W-1:0] rptr;
    wire [ADDR_W-1:0] rptr_next = rptr + PTR_ONE;

    assign full         = (count == DEPTH_U);
    assign empty        = (count == CNT_ZERO);
    assign almost_full  = (count >= AF_TH_U);
    assign almost_empty = (count <= AE_TH_U);

    wire wr_accept = !flush && wr_en && !full;
    wire rd_accept = !flush && rd_en && !empty;

    assign overflow  = !flush && wr_en && full;
    assign underflow = !flush && rd_en && empty;

    always @(posedge clk) begin
        if (wr_accept) begin
            mem[wptr] <= din;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr  <= PTR_ZERO;
            rptr  <= PTR_ZERO;
            count <= CNT_ZERO;
            dout  <= {DATA_WIDTH{1'b0}};
        end else if (flush) begin
            wptr  <= PTR_ZERO;
            rptr  <= PTR_ZERO;
            count <= CNT_ZERO;
            dout  <= {DATA_WIDTH{1'b0}};
        end else begin
            if (wr_accept) begin
                wptr <= wptr + PTR_ONE;
            end
            if (rd_accept) begin
                rptr <= rptr_next;
            end

            case ({wr_accept, rd_accept})
                2'b10:   count <= count + CNT_ONE;
                2'b01:   count <= count - CNT_ONE;
                default: count <= count;
            endcase

            // Registered FWFT head maintenance: bypass din when becoming new head
            if (empty && wr_accept) begin
                dout <= din;
            end else if (rd_accept) begin
                if ((count == CNT_ONE) && wr_accept) begin
                    dout <= din;
                end else if (count > CNT_ONE) begin
                    dout <= mem[rptr_next];
                end else begin
                    dout <= {DATA_WIDTH{1'b0}};
                end
            end
        end
    end

endmodule
