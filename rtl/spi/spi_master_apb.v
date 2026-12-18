`timescale 1ns/1ps
// =============================================================================
// Module  : spi_master_apb
// Purpose : AMBA APB3 wrapper for spi_master_core.
//   CTRL: [0] en, [1] tx_flush (WO), [2] rx_flush (WO), [3] loopback, [4] cs_hold
//   CFG : [15:0] sclk_div, [16] cpol, [17] cpha, [18] lsb_first, [21:19] cs_sel
//   EVT : [0] xfer_done, [1] tx_ovf, [2] rx_ovf, [3] rx_udf, [4] bad_cs, [5] timeout
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module spi_master_apb #(
    parameter DATA_WIDTH    = 8,
    parameter FIFO_ADDR_W   = 4,
    parameter NUM_CS        = 4,
    parameter SYNC_STAGES   = 2,
    parameter RESET_SYNC_EN = 1
) (
    input  wire                  clk,
    input  wire                  rst_n,

    input  wire                  psel,
    input  wire                  penable,
    input  wire                  pwrite,
    input  wire [7:0]            paddr,
    input  wire [31:0]           pwdata,
    output wire [31:0]           prdata,
    output wire                  pready,
    output wire                  pslverr,

    output wire                  irq,

    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire [NUM_CS-1:0]     spi_cs_n
);
    localparam [31:0] IP_ID_VAL = 32'h5350_0200; // "SP" v2.0

    wire                  sync_rst_n;
    wire [7:0]            ctrl;
    wire [7:0]            ctrl_pulse;
    wire [31:0]           cfg;
    wire [31:0]           timeout_reg;
    wire                  tx_wr_en;
    wire                  rx_rd_en;
    wire [DATA_WIDTH-1:0] rx_rd_data;
    wire [31:0]           rx_rd_ext;

    generate
        if (DATA_WIDTH == 32) begin : g_rx32
            assign rx_rd_ext = rx_rd_data;
        end else begin : g_rxn
            assign rx_rd_ext = {{(32 - DATA_WIDTH){1'b0}}, rx_rd_data};
        end
    endgenerate

    wire        busy;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [8:0]  evt_pulse;

    spi_master_core #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_ADDR_W (FIFO_ADDR_W),
        .NUM_CS      (NUM_CS),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk             (clk),
        .rst_n           (sync_rst_n),
        .en              (ctrl[0]),
        .tx_fifo_flush   (ctrl_pulse[1]),
        .rx_fifo_flush   (ctrl_pulse[2]),
        .loopback_en     (ctrl[3]),
        .sclk_div        (cfg[15:0]),
        .cpol            (cfg[16]),
        .cpha            (cfg[17]),
        .lsb_first       (cfg[18]),
        .cs_hold         (ctrl[4]),
        .cs_sel          (cfg[21:19]),
        .timeout_cycles  (timeout_reg),
        .tx_wr_en        (tx_wr_en),
        .tx_wr_data      (pwdata[DATA_WIDTH-1:0]),
        .rx_rd_en        (rx_rd_en),
        .rx_rd_data      (rx_rd_data),
        .busy            (busy),
        .tx_full         (tx_full),
        .tx_empty        (tx_empty),
        .tx_almost_full  (tx_almost_full),
        .tx_almost_empty (tx_almost_empty),
        .rx_full         (rx_full),
        .rx_empty        (rx_empty),
        .rx_almost_full  (rx_almost_full),
        .rx_almost_empty (rx_almost_empty),
        .tx_count        (tx_count),
        .rx_count        (rx_count),
        .evt_pulse       (evt_pulse),
        .spi_sclk        (spi_sclk),
        .spi_mosi        (spi_mosi),
        .spi_miso        (spi_miso),
        .spi_cs_n        (spi_cs_n)
    );

    apb_reg_if #(
        .IP_ID         (IP_ID_VAL),
        .CTRL_MASK     (8'h19),
        .CTRL_RESET    (8'h00),
        .CTRL_PLS_MASK (8'h06),
        .CFG_MASK      (32'h003F_FFFF),
        .CFG_RESET     (32'h0000_0004),
        .CFG2_MASK     (32'h0000_0000),
        .CFG2_RESET    (32'h0000_0000),
        .EVT_MASK      (9'h13F),
        .SYNC_STAGES   (SYNC_STAGES),
        .RESET_SYNC_EN (RESET_SYNC_EN)
    ) u_regs (
        .clk             (clk),
        .rst_n           (rst_n),
        .psel            (psel),
        .penable         (penable),
        .pwrite          (pwrite),
        .paddr           (paddr),
        .pwdata          (pwdata),
        .prdata          (prdata),
        .pready          (pready),
        .pslverr         (pslverr),
        .sync_rst_n      (sync_rst_n),
        .irq             (irq),
        .ctrl            (ctrl),
        .ctrl_pulse      (ctrl_pulse),
        .cfg             (cfg),
        .cfg2            (),
        .timeout_reg     (timeout_reg),
        .tx_wr_en        (tx_wr_en),
        .rx_rd_en        (rx_rd_en),
        .activity        ({1'b0, busy}),
        .tx_empty        (tx_empty),
        .tx_full         (tx_full),
        .tx_almost_empty (tx_almost_empty),
        .tx_almost_full  (tx_almost_full),
        .rx_empty        (rx_empty),
        .rx_full         (rx_full),
        .rx_almost_empty (rx_almost_empty),
        .rx_almost_full  (rx_almost_full),
        .tx_count        (tx_count),
        .rx_count        (rx_count),
        .rx_data         (rx_rd_ext),
        .evt_pulse       (evt_pulse)
    );

endmodule
