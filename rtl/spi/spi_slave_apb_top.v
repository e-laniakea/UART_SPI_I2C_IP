`timescale 1ns/1ps
// =============================================================================
// Module : spi_slave_apb_top
// Purpose: AMBA APB3 slave wrapper around synchronous DO-254 SPI Slave core.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-SPIS-001..006
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_slave_apb_top #(
    parameter integer DATA_WIDTH    = 8,
    parameter integer FIFO_DEPTH    = 16,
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

    // Physical SPI Slave Pins
    input  wire                  spi_cs_n,
    input  wire                  spi_sclk,
    input  wire                  spi_mosi,
    output wire                  spi_miso_o,
    output wire                  spi_miso_oe_n
);
    localparam [31:0] IP_ID_VAL = 32'h5353_0100; // "SS" v1.0

    wire sync_rst_n, tx_wr_en, rx_rd_en;
    wire [5:0] ctrl;
    wire [31:0] cfg, timeout_reg;
    wire tx_flush_p, rx_flush_p, err_cnt_clr_p;
    wire [7:0] err_clr_p;
    wire [DATA_WIDTH-1:0]  rx_rd_data;

    wire                   busy;
    wire                   tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire                   rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0]            tx_count, rx_count;
    wire [7:0]             err_status;
    wire [15:0]            tx_udf_cnt, rx_ovf_cnt;

    wire [DATA_WIDTH-1:0]  idle_fill_ext;
    wire [31:0]            rx_rd_ext;

    generate
        if (DATA_WIDTH == 8) begin : G_FILL8
            assign idle_fill_ext = cfg[7:0];
        end else if (DATA_WIDTH == 16) begin : G_FILL16
            assign idle_fill_ext = cfg[15:0];
        end else begin : G_FILL32
            assign idle_fill_ext = {cfg[15:0], cfg[15:0]};
        end

        if (DATA_WIDTH == 32) begin : G_RX32
            assign rx_rd_ext = rx_rd_data;
        end else begin : G_RXN
            assign rx_rd_ext = {{(32 - DATA_WIDTH){1'b0}}, rx_rd_data};
        end
    endgenerate

    spi_slave_core_ext #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_DEPTH  (FIFO_DEPTH),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl[0]),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .err_cnt_clr    (err_cnt_clr_p),
        .timeout_cycles (timeout_reg),
        .cpol           (cfg[16]),
        .cpha           (cfg[17]),
        .lsb_first      (cfg[18]),
        .idle_fill      (idle_fill_ext),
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
        .tx_udf_cnt     (tx_udf_cnt),
        .rx_ovf_cnt     (rx_ovf_cnt),
        .spi_cs_n       (spi_cs_n),
        .spi_sclk       (spi_sclk),
        .spi_mosi       (spi_mosi),
        .spi_miso_o     (spi_miso_o),
        .spi_miso_oe_n  (spi_miso_oe_n)
    );

    serial_apb_regs #(
        .IP_ID(IP_ID_VAL), .SYNC_STAGES(SYNC_STAGES), .RESET_SYNC_EN(RESET_SYNC_EN),
        .CTRL_MASK(6'h01), .CTRL_RESET(6'h00),
        .CFG_MASK(32'h0007ffff), .CFG_RESET(32'h0000ffff)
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
        .err_counts({rx_ovf_cnt, tx_udf_cnt}), .rx_data(rx_rd_ext)
    );
endmodule
