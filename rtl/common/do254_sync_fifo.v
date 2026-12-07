`timescale 1ns/1ps
// =============================================================================
// Module : do254_sync_fifo
// Purpose: Synchronous single-clock FWFT FIFO backed by Distributed LUT-RAM.
//          Provides synchronous flush, almost_full/almost_empty, sticky-capable
//          single-cycle overflow/underflow pulses, and exact live count.
// Requirements: REQ-COM-004
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module do254_sync_fifo #(
    parameter integer DATA_WIDTH          = 8,
    parameter integer DEPTH               = 16,
    parameter integer ALMOST_FULL_THRESH  = (DEPTH > 2) ? (DEPTH - 2) : (DEPTH - 1),
    parameter integer ALMOST_EMPTY_THRESH = 2
) (
    input  wire                      clk,
    input  wire                      rst_n,
    input  wire                      flush,

    input  wire                      wr_en,
    input  wire [DATA_WIDTH-1:0]     din,
    input  wire                      rd_en,
    output wire [DATA_WIDTH-1:0]     dout,

    output wire                      full,
    output wire                      empty,
    output wire                      almost_full,
    output wire                      almost_empty,
    output reg                       overflow,
    output reg                       underflow,
    output reg  [$clog2(DEPTH+1)-1:0] count
);
    localparam integer ADDR_W = $clog2(DEPTH);
    localparam integer CNT_W  = $clog2(DEPTH + 1);

    // synthesis translate_off
    initial begin
        if (DATA_WIDTH < 1)
            $fatal(1, "do254_sync_fifo: DATA_WIDTH (%0d) must be >= 1", DATA_WIDTH);
        if ((DEPTH < 4) || ((DEPTH & (DEPTH - 1)) != 0))
            $fatal(1, "do254_sync_fifo: DEPTH (%0d) must be a power of 2 >= 4", DEPTH);
        if (ALMOST_FULL_THRESH < 1 || ALMOST_FULL_THRESH > DEPTH)
            $fatal(1, "do254_sync_fifo: ALMOST_FULL_THRESH (%0d) out of range", ALMOST_FULL_THRESH);
        if (ALMOST_EMPTY_THRESH < 0 || ALMOST_EMPTY_THRESH >= DEPTH)
            $fatal(1, "do254_sync_fifo: ALMOST_EMPTY_THRESH (%0d) out of range", ALMOST_EMPTY_THRESH);
    end
    // synthesis translate_on

    (* ram_style = "distributed" *)
    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    reg [ADDR_W-1:0] wptr;
    reg [ADDR_W-1:0] rptr;

    wire wr_accept = !flush && wr_en && !full;
    wire rd_accept = !flush && rd_en && !empty;

    assign full         = (count == DEPTH[CNT_W-1:0]);
    assign empty        = (count == {CNT_W{1'b0}});
    assign almost_full  = (count >= ALMOST_FULL_THRESH[CNT_W-1:0]);
    assign almost_empty = (count <= ALMOST_EMPTY_THRESH[CNT_W-1:0]);
    assign dout         = mem[rptr];

    always @(posedge clk) begin
        if (wr_accept)
            mem[wptr] <= din;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr      <= {ADDR_W{1'b0}};
            rptr      <= {ADDR_W{1'b0}};
            count     <= {CNT_W{1'b0}};
            overflow  <= 1'b0;
            underflow <= 1'b0;
        end else if (flush) begin
            wptr      <= {ADDR_W{1'b0}};
            rptr      <= {ADDR_W{1'b0}};
            count     <= {CNT_W{1'b0}};
            overflow  <= 1'b0;
            underflow <= 1'b0;
        end else begin
            if (wr_accept)
                wptr <= wptr + 1'b1;
            if (rd_accept)
                rptr <= rptr + 1'b1;

            case ({wr_accept, rd_accept})
                2'b10:   count <= count + 1'b1;
                2'b01:   count <= count - 1'b1;
                default: count <= count;
            endcase

            overflow  <= wr_en && full;
            underflow <= rd_en && empty;
        end
    end

endmodule
