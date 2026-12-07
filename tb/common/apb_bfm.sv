`timescale 1ns/1ps
// =============================================================================
// Interface : apb_if
// Purpose   : Reusable AMBA APB3 Master BFM interface with protocol assertions
//             and blocking read/write/expect helper tasks for unit tests.
// =============================================================================
interface apb_if #(parameter int ADDR_W = 12) (input logic clk, input logic rst_n);
    logic              psel;
    logic              penable;
    logic              pwrite;
    logic [ADDR_W-1:0] paddr;
    logic [31:0]       pwdata;
    logic [31:0]       prdata;
    logic              pready;
    logic              pslverr;

    initial begin
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;
        paddr   = '0;
        pwdata  = 32'd0;
    end

    task automatic apb_write(
        input  logic [ADDR_W-1:0] addr,
        input  logic [31:0]       wdata,
        output logic              slverr
    );
        @(negedge clk);
        psel    <= 1'b1;
        penable <= 1'b0;
        pwrite  <= 1'b1;
        paddr   <= addr;
        pwdata  <= wdata;

        @(negedge clk);
        penable <= 1'b1;
        do @(posedge clk); while (!pready);
        slverr = pslverr;

        @(negedge clk);
        psel    <= 1'b0;
        penable <= 1'b0;
        pwrite  <= 1'b0;
    endtask

    task automatic apb_read(
        input  logic [ADDR_W-1:0] addr,
        output logic [31:0]       rdata,
        output logic              slverr
    );
        @(negedge clk);
        psel    <= 1'b1;
        penable <= 1'b0;
        pwrite  <= 1'b0;
        paddr   <= addr;
        pwdata  <= 32'd0;

        @(negedge clk);
        penable <= 1'b1;
        do @(posedge clk); while (!pready);
        rdata  = prdata;
        slverr = pslverr;

        @(negedge clk);
        psel    <= 1'b0;
        penable <= 1'b0;
    endtask

    // APB3 protocol checker
    always @(posedge clk) begin
        if (rst_n) begin
            if (penable && !psel)
                $error("%0t [APB_ASSERT] penable=1 while psel=0", $time);
            if ($isunknown({psel, penable}))
                $error("%0t [APB_ASSERT] X/Z on psel/penable", $time);
        end
    end
endinterface
