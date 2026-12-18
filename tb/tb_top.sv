`timescale 1ns/1ps
// =============================================================================
// Module : tb_top
// Purpose: Parameterized UVM 1.2 testbench top for serial_subsys_apb.
//          Supports runtime clock period (+CLK_PERIOD_NS=5 / 10 / 20),
//          compile-time SPI_DATA_WIDTH (-G SPI_DATA_WIDTH=8/16/32), and
//          SEU fault-injection hook across all 6 distance-2 one-hot FSMs.
// =============================================================================
module tb_top #(
    parameter integer SPI_DATA_WIDTH = 8,
    parameter integer FIFO_ADDR_W    = 4,
    parameter integer SPI_NUM_CS     = 4,
    parameter integer SYNC_STAGES    = 2,
    parameter integer FILTER_STAGES  = 3
);
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    import serial_tests_pkg::*;

    realtime clk_period_ns = 10.0; // Default 100 MHz
    logic    clk           = 1'b0;

    initial begin
        void'($value$plusargs("CLK_PERIOD_NS=%f", clk_period_ns));
        forever #(clk_period_ns / 2.0) clk = ~clk;
    end

    apb_if               apb_vif  (clk);
    uart_if              uart_vif (clk);
    spi_if #(SPI_NUM_CS) spi_vif  (clk);
    i2c_if               i2c_vif  (clk);
    seu_if               seu_vif  (clk);

    serial_subsys_apb #(
        .FIFO_ADDR_W    (FIFO_ADDR_W),
        .SPI_DATA_WIDTH (SPI_DATA_WIDTH),
        .SPI_NUM_CS     (SPI_NUM_CS),
        .SYNC_STAGES    (SYNC_STAGES),
        .FILTER_STAGES  (FILTER_STAGES),
        .RESET_SYNC_EN  (1)
    ) dut (
        .clk             (clk),
        .rst_n           (apb_vif.rst_n),

        .psel            (apb_vif.psel),
        .penable         (apb_vif.penable),
        .pwrite          (apb_vif.pwrite),
        .paddr           (apb_vif.paddr),
        .pwdata          (apb_vif.pwdata),
        .prdata          (apb_vif.prdata),
        .pready          (apb_vif.pready),
        .pslverr         (apb_vif.pslverr),

        .irq_vec         (apb_vif.irq_vec),
        .irq_any         (apb_vif.irq_any),

        .uart_rxd        (uart_vif.rxd),
        .uart_txd        (uart_vif.txd),

        .spi_m_sclk      (spi_vif.m_sclk),
        .spi_m_mosi      (spi_vif.m_mosi),
        .spi_m_miso      (spi_vif.m_miso),
        .spi_m_cs_n      (spi_vif.m_cs_n),

        .spi_s_cs_n      (spi_vif.s_cs_n),
        .spi_s_sclk      (spi_vif.s_sclk),
        .spi_s_mosi      (spi_vif.s_mosi),
        .spi_s_miso_o    (spi_vif.s_miso_o),
        .spi_s_miso_oe_n (spi_vif.s_miso_oe_n),

        .i2c_m_scl_i     (i2c_vif.m_scl_bus),
        .i2c_m_scl_o     (i2c_vif.m_dut_scl_o),
        .i2c_m_scl_oe_n  (i2c_vif.m_dut_scl_oe_n),
        .i2c_m_sda_i     (i2c_vif.m_sda_bus),
        .i2c_m_sda_o     (i2c_vif.m_dut_sda_o),
        .i2c_m_sda_oe_n  (i2c_vif.m_dut_sda_oe_n),

        .i2c_s_scl_i     (i2c_vif.s_scl_bus),
        .i2c_s_scl_o     (i2c_vif.s_dut_scl_o),
        .i2c_s_scl_oe_n  (i2c_vif.s_dut_scl_oe_n),
        .i2c_s_sda_i     (i2c_vif.s_sda_bus),
        .i2c_s_sda_o     (i2c_vif.s_dut_sda_o),
        .i2c_s_sda_oe_n  (i2c_vif.s_dut_sda_oe_n)
    );

    // Live combinational mirror of selected FSM state for tc_fsm_seu
    always @(*) begin
        case (seu_vif.fsm_id)
            3'd0:    seu_vif.obs_state = {6'd0,  dut.u_uart.u_core.u_tx.state};
            3'd1:    seu_vif.obs_state = {6'd0,  dut.u_uart.u_core.u_rx.state};
            3'd2:    seu_vif.obs_state = {7'd0,  dut.u_spi_master.u_core.state};
            3'd3:    seu_vif.obs_state = {10'd0, dut.u_spi_slave.u_core.state};
            3'd4:    seu_vif.obs_state =         dut.u_i2c_master.u_core.state;
            3'd5:    seu_vif.obs_state = {5'd0,  dut.u_i2c_slave.u_core.state};
            default: seu_vif.obs_state = 12'd0;
        endcase
    end

    // Single-cycle SEU injector responder
    initial begin
        seu_vif.req        = 1'b0;
        seu_vif.ack        = 1'b0;
        seu_vif.fsm_id     = 3'd0;
        seu_vif.inject_vec = 12'd0;
        forever begin
            @(posedge seu_vif.req);
            case (seu_vif.fsm_id)
                3'd0: dut.u_uart.u_core.u_tx.state       = seu_vif.inject_vec[5:0];
                3'd1: dut.u_uart.u_core.u_rx.state       = seu_vif.inject_vec[5:0];
                3'd2: dut.u_spi_master.u_core.state      = seu_vif.inject_vec[4:0];
                3'd3: dut.u_spi_slave.u_core.state       = seu_vif.inject_vec[1:0];
                3'd4: dut.u_i2c_master.u_core.state      = seu_vif.inject_vec[11:0];
                3'd5: dut.u_i2c_slave.u_core.state       = seu_vif.inject_vec[6:0];
                default: ;
            endcase
            @(posedge clk); #1;
            seu_vif.ack = 1'b1;
            @(negedge seu_vif.req);
            seu_vif.ack = 1'b0;
        end
    end

    initial begin
        void'($value$plusargs("CLK_PERIOD_NS=%f", clk_period_ns));
        uvm_config_db#(virtual apb_if)::set(null, "*", "apb_vif", apb_vif);
        uvm_config_db#(virtual uart_if)::set(null, "*", "uart_vif", uart_vif);
        uvm_config_db#(virtual spi_if #(SPI_NUM_CS))::set(null, "*", "spi_vif", spi_vif);
        uvm_config_db#(virtual i2c_if)::set(null, "*", "i2c_vif", i2c_vif);
        uvm_config_db#(virtual seu_if)::set(null, "*", "seu_vif", seu_vif);
        uvm_config_db#(realtime)::set(null, "*", "clk_period_ns", clk_period_ns);
        uvm_config_db#(int)::set(null, "*", "spi_data_width", SPI_DATA_WIDTH);
        run_test();
    end

    // Global simulation safety watchdog
    initial begin
        #80_000_000;
        `uvm_fatal("WATCHDOG", "Global 80 ms simulation timeout exceeded")
    end
endmodule
