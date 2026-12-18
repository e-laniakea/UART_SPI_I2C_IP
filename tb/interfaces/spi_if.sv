`timescale 1ns/1ps
// =============================================================================
// Interface: spi_if
// Purpose  : Independent SPI Master-side and SPI Slave-side physical pin sets.
// =============================================================================
interface spi_if #(
    parameter NUM_CS = 4
) (input logic clk);
    // DUT SPI Master pins (connected to external SPI Slave VIP)
    logic              m_sclk;
    logic              m_mosi;
    logic              m_miso;
    logic [NUM_CS-1:0] m_cs_n;

    // DUT SPI Slave pins (driven by external SPI Master VIP)
    logic              s_cs_n;
    logic              s_sclk;
    logic              s_mosi;
    logic              s_miso_o;
    logic              s_miso_oe_n;
    wire               s_miso_pin = (!s_miso_oe_n) ? s_miso_o : 1'bz;
endinterface
