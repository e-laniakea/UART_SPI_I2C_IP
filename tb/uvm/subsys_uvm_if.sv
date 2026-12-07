`timescale 1ns/1ps
// =============================================================================
// Interface : subsys_uvm_if
// Purpose   : UVM virtual interface binding APB3 host bus, unified interrupts,
//             and physical interconnect controls for serial_subsys_apb_top.
// =============================================================================
interface subsys_uvm_if;
    logic        clk   = 1'b0;
    logic        rst_n = 1'b0;

    logic        psel    = 1'b0;
    logic        penable = 1'b0;
    logic        pwrite  = 1'b0;
    logic [11:0] paddr   = 12'd0;
    logic [31:0] pwdata  = 32'd0;
    logic [31:0] prdata;
    logic        pready;
    logic        pslverr;

    logic [4:0]  irq_vec;
    logic        irq_any;

    always #10 clk = ~clk; // 50 MHz system clock
endinterface
