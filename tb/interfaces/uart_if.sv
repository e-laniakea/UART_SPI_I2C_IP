`timescale 1ns/1ps
// =============================================================================
// Interface: uart_if
// Purpose  : Independent full-duplex UART serial pin interface.
// =============================================================================
interface uart_if (input logic clk);
    logic rxd; // Driven by UART VIP -> DUT uart_rxd
    logic txd; // Driven by DUT uart_txd -> UART VIP
endinterface
