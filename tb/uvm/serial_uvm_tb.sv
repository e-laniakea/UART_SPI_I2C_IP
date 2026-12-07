`timescale 1ns/1ps
// =============================================================================
// Module : serial_uvm_tb
// Purpose: Top-level UVM 1.2 harness for serial_subsys_apb_top wiring UART
//          loopback, SPI Master<->Slave, and open-drain I2C Master<->Slave.
// =============================================================================
module serial_uvm_tb;
    import uvm_pkg::*;
    import serial_uvm_pkg::*;

    subsys_uvm_if vif();

    wire       uart_txd;
    wire       spi_sclk, spi_mosi;
    wire [3:0] spi_cs_n;
    wire       spi_miso_o, spi_miso_oe_n;
    wire       spi_miso = (!spi_miso_oe_n) ? spi_miso_o : 1'b1;

    wire m_scl_o, m_scl_oe_n, m_sda_o, m_sda_oe_n;
    wire s_scl_o, s_scl_oe_n, s_sda_o, s_sda_oe_n;
    wire i2c_scl_bus = !((!m_scl_oe_n) || (!s_scl_oe_n));
    wire i2c_sda_bus = !((!m_sda_oe_n) || (!s_sda_oe_n));

    serial_subsys_apb_top #(
        .FIFO_DEPTH     (16),
        .SPI_DATA_WIDTH (8),
        .SPI_NUM_CS     (4),
        .SYNC_STAGES    (2),
        .FILTER_STAGES  (3),
        .RESET_SYNC_EN  (1)
    ) dut (
        .clk             (vif.clk),
        .rst_n           (vif.rst_n),
        .psel            (vif.psel),
        .penable         (vif.penable),
        .pwrite          (vif.pwrite),
        .paddr           (vif.paddr),
        .pwdata          (vif.pwdata),
        .prdata          (vif.prdata),
        .pready          (vif.pready),
        .pslverr         (vif.pslverr),
        .irq_vec         (vif.irq_vec),
        .irq_any         (vif.irq_any),
        .uart_rxd        (uart_txd),
        .uart_txd        (uart_txd),
        .spi_m_sclk      (spi_sclk),
        .spi_m_mosi      (spi_mosi),
        .spi_m_miso      (spi_miso),
        .spi_m_cs_n      (spi_cs_n),
        .spi_s_cs_n      (spi_cs_n[0]),
        .spi_s_sclk      (spi_sclk),
        .spi_s_mosi      (spi_mosi),
        .spi_s_miso_o    (spi_miso_o),
        .spi_s_miso_oe_n (spi_miso_oe_n),
        .i2c_m_scl_i     (i2c_scl_bus),
        .i2c_m_scl_o     (m_scl_o),
        .i2c_m_scl_oe_n  (m_scl_oe_n),
        .i2c_m_sda_i     (i2c_sda_bus),
        .i2c_m_sda_o     (m_sda_o),
        .i2c_m_sda_oe_n  (m_sda_oe_n),
        .i2c_s_scl_i     (i2c_scl_bus),
        .i2c_s_scl_o     (s_scl_o),
        .i2c_s_scl_oe_n  (s_scl_oe_n),
        .i2c_s_sda_i     (i2c_sda_bus),
        .i2c_s_sda_o     (s_sda_o),
        .i2c_s_sda_oe_n  (s_sda_oe_n)
    );

    initial begin
        uvm_config_db#(virtual subsys_uvm_if)::set(null, "*", "vif", vif);
        run_test("serial_subsys_test");
    end
endmodule
