`timescale 1ns/1ps
// =============================================================================
// Module : serial_subsys_apb_top
// Purpose: Unified APB3 Serial Peripheral Subsystem integrating DO-254 UART,
//          SPI Master, SPI Slave, I2C Master, and I2C Slave behind a 12-bit
//          APB3 address decoder:
//            0x000..0x0FF : UART         (ID 0x5541_0100)
//            0x100..0x1FF : SPI Master   (ID 0x5350_0100)
//            0x200..0x2FF : SPI Slave    (ID 0x5353_0100)
//            0x300..0x3FF : I2C Master   (ID 0x4932_0100)
//            0x400..0x4FF : I2C Slave    (ID 0x4953_0100)
//            0x500..0xFFF : Unmapped (returns pslverr = 1)
// Requirements: REQ-COM-005..007
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module serial_subsys_apb_top #(
    parameter integer FIFO_DEPTH     = 16,
    parameter integer SPI_DATA_WIDTH = 8,
    parameter integer SPI_NUM_CS     = 4,
    parameter integer SYNC_STAGES    = 2,
    parameter integer FILTER_STAGES  = 3,
    parameter integer RESET_SYNC_EN  = 1
) (
    input  wire                    clk,
    input  wire                    rst_n,

    // APB3 Slave Interface
    input  wire                    psel,
    input  wire                    penable,
    input  wire                    pwrite,
    input  wire [11:0]             paddr,
    input  wire [31:0]             pwdata,
    output reg  [31:0]             prdata,
    output wire                    pready,
    output reg                     pslverr,

    output wire [4:0]              irq_vec,
    output wire                    irq_any,

    // UART Physical Pins
    input  wire                    uart_rxd,
    output wire                    uart_txd,

    // SPI Master Physical Pins
    output wire                    spi_m_sclk,
    output wire                    spi_m_mosi,
    input  wire                    spi_m_miso,
    output wire [SPI_NUM_CS-1:0]   spi_m_cs_n,

    // SPI Slave Physical Pins
    input  wire                    spi_s_cs_n,
    input  wire                    spi_s_sclk,
    input  wire                    spi_s_mosi,
    output wire                    spi_s_miso_o,
    output wire                    spi_s_miso_oe_n,

    // I2C Master Split Open-Drain Pins
    input  wire                    i2c_m_scl_i,
    output wire                    i2c_m_scl_o,
    output wire                    i2c_m_scl_oe_n,
    input  wire                    i2c_m_sda_i,
    output wire                    i2c_m_sda_o,
    output wire                    i2c_m_sda_oe_n,

    // I2C Slave Split Open-Drain Pins
    input  wire                    i2c_s_scl_i,
    output wire                    i2c_s_scl_o,
    output wire                    i2c_s_scl_oe_n,
    input  wire                    i2c_s_sda_i,
    output wire                    i2c_s_sda_o,
    output wire                    i2c_s_sda_oe_n
);
    // One release edge for every peripheral on this clock.
    wire local_rst_n;
    generate
        if (RESET_SYNC_EN != 0) begin : G_RST_SYNC
            do254_rst_sync #(.STAGES(SYNC_STAGES)) u_rst_sync (
                .clk(clk), .async_rst_n(rst_n), .sync_rst_n(local_rst_n), .rst_busy()
            );
        end else begin : G_DIRECT
            assign local_rst_n = rst_n;
        end
    endgenerate

    wire [3:0] slot = paddr[11:8];

    wire psel_uart  = psel && (slot == 4'h0);
    wire psel_spim  = psel && (slot == 4'h1);
    wire psel_spis  = psel && (slot == 4'h2);
    wire psel_i2cm  = psel && (slot == 4'h3);
    wire psel_i2cs  = psel && (slot == 4'h4);

    wire [31:0] prdata_uart, prdata_spim, prdata_spis, prdata_i2cm, prdata_i2cs;
    wire        pready_uart, pready_spim, pready_spis, pready_i2cm, pready_i2cs;
    wire        pslverr_uart, pslverr_spim, pslverr_spis, pslverr_i2cm, pslverr_i2cs;

    uart_apb_top #(
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .RESET_SYNC_EN (0)
    ) u_uart (
        .clk     (clk),
        .rst_n   (local_rst_n),
        .psel    (psel_uart),
        .penable (penable),
        .pwrite  (pwrite),
        .paddr   (paddr[7:0]),
        .pwdata  (pwdata),
        .prdata  (prdata_uart),
        .pready  (pready_uart),
        .pslverr (pslverr_uart),
        .irq     (irq_vec[0]),
        .rxd     (uart_rxd),
        .txd     (uart_txd)
    );

    spi_master_apb_top #(
        .DATA_WIDTH    (SPI_DATA_WIDTH),
        .FIFO_DEPTH    (FIFO_DEPTH),
        .NUM_CS        (SPI_NUM_CS),
        .SYNC_STAGES   (SYNC_STAGES),
        .RESET_SYNC_EN (0)
    ) u_spi_master (
        .clk      (clk),
        .rst_n    (local_rst_n),
        .psel     (psel_spim),
        .penable  (penable),
        .pwrite   (pwrite),
        .paddr    (paddr[7:0]),
        .pwdata   (pwdata),
        .prdata   (prdata_spim),
        .pready   (pready_spim),
        .pslverr  (pslverr_spim),
        .irq      (irq_vec[1]),
        .spi_sclk (spi_m_sclk),
        .spi_mosi (spi_m_mosi),
        .spi_miso (spi_m_miso),
        .spi_cs_n (spi_m_cs_n)
    );

    spi_slave_apb_top #(
        .DATA_WIDTH    (SPI_DATA_WIDTH),
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .RESET_SYNC_EN (0)
    ) u_spi_slave (
        .clk           (clk),
        .rst_n         (local_rst_n),
        .psel          (psel_spis),
        .penable       (penable),
        .pwrite        (pwrite),
        .paddr         (paddr[7:0]),
        .pwdata        (pwdata),
        .prdata        (prdata_spis),
        .pready        (pready_spis),
        .pslverr       (pslverr_spis),
        .irq           (irq_vec[2]),
        .spi_cs_n      (spi_s_cs_n),
        .spi_sclk      (spi_s_sclk),
        .spi_mosi      (spi_s_mosi),
        .spi_miso_o    (spi_s_miso_o),
        .spi_miso_oe_n (spi_s_miso_oe_n)
    );

    i2c_master_apb_top #(
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .FILTER_STAGES (FILTER_STAGES),
        .RESET_SYNC_EN (0)
    ) u_i2c_master (
        .clk      (clk),
        .rst_n    (local_rst_n),
        .psel     (psel_i2cm),
        .penable  (penable),
        .pwrite   (pwrite),
        .paddr    (paddr[7:0]),
        .pwdata   (pwdata),
        .prdata   (prdata_i2cm),
        .pready   (pready_i2cm),
        .pslverr  (pslverr_i2cm),
        .irq      (irq_vec[3]),
        .scl_i    (i2c_m_scl_i),
        .scl_o    (i2c_m_scl_o),
        .scl_oe_n (i2c_m_scl_oe_n),
        .sda_i    (i2c_m_sda_i),
        .sda_o    (i2c_m_sda_o),
        .sda_oe_n (i2c_m_sda_oe_n)
    );

    i2c_slave_apb_top #(
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .FILTER_STAGES (FILTER_STAGES),
        .RESET_SYNC_EN (0)
    ) u_i2c_slave (
        .clk      (clk),
        .rst_n    (local_rst_n),
        .psel     (psel_i2cs),
        .penable  (penable),
        .pwrite   (pwrite),
        .paddr    (paddr[7:0]),
        .pwdata   (pwdata),
        .prdata   (prdata_i2cs),
        .pready   (pready_i2cs),
        .pslverr  (pslverr_i2cs),
        .irq      (irq_vec[4]),
        .scl_i    (i2c_s_scl_i),
        .scl_o    (i2c_s_scl_o),
        .scl_oe_n (i2c_s_scl_oe_n),
        .sda_i    (i2c_s_sda_i),
        .sda_o    (i2c_s_sda_o),
        .sda_oe_n (i2c_s_sda_oe_n)
    );

    assign irq_any = |irq_vec;
    assign pready  = (pready_uart & pready_spim & pready_spis & pready_i2cm & pready_i2cs);

    always @(*) begin
        prdata  = 32'd0;
        pslverr = 1'b0;
        if (psel) begin
            case (slot)
                4'h0: begin prdata = prdata_uart; pslverr = pslverr_uart; end
                4'h1: begin prdata = prdata_spim; pslverr = pslverr_spim; end
                4'h2: begin prdata = prdata_spis; pslverr = pslverr_spis; end
                4'h3: begin prdata = prdata_i2cm; pslverr = pslverr_i2cm; end
                4'h4: begin prdata = prdata_i2cs; pslverr = pslverr_i2cs; end
                default: pslverr = 1'b1;
            endcase
        end
    end

endmodule
