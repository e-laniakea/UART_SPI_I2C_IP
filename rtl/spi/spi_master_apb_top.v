`timescale 1ns/1ps
// =============================================================================
// Module : spi_master_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 SPI Master core with reset
//          synchronizer, unified CSR map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and maskable interrupts.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-SPIM-001..009
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_master_apb_top #(
    parameter integer DATA_WIDTH    = 8,
    parameter integer FIFO_DEPTH    = 16,
    parameter integer NUM_CS        = 4,
    parameter integer SYNC_STAGES   = 2,
    parameter integer RESET_SYNC_EN = 1
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // APB3 Slave Interface
    input  wire                  psel,
    input  wire                  penable,
    input  wire                  pwrite,
    input  wire [7:0]            paddr,
    input  wire [31:0]           pwdata,
    output wire [31:0]           prdata,
    output wire                  pready,
    output wire                  pslverr,

    output wire                  irq,

    // Physical SPI Master Pins
    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire [NUM_CS-1:0]     spi_cs_n
);
    localparam [31:0] IP_ID_VAL = 32'h5350_0100; // "SP" v1.0

    wire sync_rst_n, tx_wr_en, rx_rd_en;
    wire [5:0] ctrl;
    wire [31:0] cfg, timeout_reg;
    wire tx_flush_p, rx_flush_p, err_cnt_clr_p;
    wire [7:0] err_clr_p;
    wire [DATA_WIDTH-1:0]  rx_rd_data;
    wire [31:0]            rx_rd_ext;

    generate
        if (DATA_WIDTH == 32) begin : G_RX32
            assign rx_rd_ext = rx_rd_data;
        end else begin : G_RXN
            assign rx_rd_ext = {{(32 - DATA_WIDTH){1'b0}}, rx_rd_data};
        end
    endgenerate

    wire                   busy;
    wire                   tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire                   rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0]            tx_count, rx_count;
    wire [7:0]             err_status;
    wire [15:0]            rx_ovf_cnt;

    spi_master_core_ext #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_DEPTH  (FIFO_DEPTH),
        .NUM_CS      (NUM_CS),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl[0]),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .loopback_en    (ctrl[3]),
        .err_cnt_clr    (err_cnt_clr_p),
        .sclk_div       (cfg[15:0]),
        .timeout_cycles (timeout_reg),
        .cpol           (cfg[16]),
        .cpha           (cfg[17]),
        .lsb_first      (cfg[18]),
        .cs_hold        (ctrl[5]),
        .cs_sel         (cfg[21:19]),
        .tx_wr_en       (tx_wr_en),
        .tx_wr_data     (pwdata[DATA_WIDTH-1:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .busy           (busy),
        .tx_full        (tx_full),
        .tx_empty       (tx_empty),
        .tx_almost_full (tx_almost_full),
        .tx_almost_empty(tx_almost_empty),
        .rx_full        (rx_full),
        .rx_empty       (rx_empty),
        .rx_almost_full (rx_almost_full),
        .rx_almost_empty(rx_almost_empty),
        .tx_count       (tx_count),
        .rx_count       (rx_count),
        .err_clr        (err_clr_p),
        .err_status     (err_status),
        .rx_ovf_cnt     (rx_ovf_cnt),
        .spi_sclk       (spi_sclk),
        .spi_mosi       (spi_mosi),
        .spi_miso       (spi_miso),
        .spi_cs_n       (spi_cs_n)
    );

    serial_apb_regs #(
        .IP_ID(IP_ID_VAL), .SYNC_STAGES(SYNC_STAGES), .RESET_SYNC_EN(RESET_SYNC_EN),
        .CTRL_MASK(6'h29), .CTRL_RESET(6'h00),
        .CFG_MASK(32'h003fffff), .CFG_RESET(32'h00000004)
    ) u_regs (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .sync_rst_n(sync_rst_n), .irq(irq), .ctrl(ctrl), .cfg(cfg), .timeout_reg(timeout_reg),
        .tx_flush_p(tx_flush_p), .rx_flush_p(rx_flush_p), .err_cnt_clr_p(err_cnt_clr_p),
        .err_clr_p(err_clr_p), .tx_wr_en(tx_wr_en), .rx_rd_en(rx_rd_en),
        .activity({1'b0, busy}), .irq_src6(~busy),
        .tx_empty(tx_empty), .tx_full(tx_full), .tx_almost_empty(tx_almost_empty),
        .tx_almost_full(tx_almost_full), .rx_empty(rx_empty), .rx_full(rx_full),
        .rx_almost_empty(rx_almost_empty), .rx_almost_full(rx_almost_full),
        .tx_count(tx_count), .rx_count(rx_count), .err_status(err_status),
        .err_counts({16'd0, rx_ovf_cnt}), .rx_data(rx_rd_ext)
    );
endmodule
