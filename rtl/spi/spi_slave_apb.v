`timescale 1ns/1ps
// =============================================================================
// Module  : spi_slave_apb
// Purpose : AMBA APB3 wrapper for spi_slave_core.
//   CTRL: [0] en, [1] tx_flush (WO), [2] rx_flush (WO)
//   CFG : [0] cpol, [1] cpha, [2] lsb_first
//   CFG2: [DATA_WIDTH-1:0] idle_fill (full 32-bit supported)
//   EVT : [0] xfer_done, [1] tx_ovf, [2] rx_ovf, [3] rx_udf,
//         [4] tx_underrun, [5] cs_abort, [6] cs_timeout
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module spi_slave_apb #(
    parameter DATA_WIDTH    = 8,
    parameter FIFO_ADDR_W   = 4,
    parameter SYNC_STAGES   = 2,
    parameter RESET_SYNC_EN = 1
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [7:0]  paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    output wire        irq,

    input  wire        spi_cs_n,
    input  wire        spi_sclk,
    input  wire        spi_mosi,
    output wire        spi_miso_o,
    output wire        spi_miso_oe_n
);
    localparam [31:0] IP_ID_VAL  = 32'h5353_0200; // "SS" v2.0
    localparam [31:0] FILL_MASK  = (DATA_WIDTH == 32) ? 32'hFFFF_FFFF :
                                   ((32'd1 << DATA_WIDTH) - 32'd1);

    wire                  sync_rst_n;
    wire [7:0]            ctrl;
    wire [7:0]            ctrl_pulse;
    wire [31:0]           cfg;
    wire [31:0]           cfg2;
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

    spi_slave_core #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_ADDR_W (FIFO_ADDR_W),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk             (clk),
        .rst_n           (sync_rst_n),
        .en              (ctrl[0]),
        .tx_fifo_flush   (ctrl_pulse[1]),
        .rx_fifo_flush   (ctrl_pulse[2]),
        .cpol            (cfg[0]),
        .cpha            (cfg[1]),
        .lsb_first       (cfg[2]),
        .idle_fill       (cfg2[DATA_WIDTH-1:0]),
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
        .spi_cs_n        (spi_cs_n),
        .spi_sclk        (spi_sclk),
        .spi_mosi        (spi_mosi),
        .spi_miso_o      (spi_miso_o),
        .spi_miso_oe_n   (spi_miso_oe_n)
    );

    apb_reg_if #(
        .IP_ID         (IP_ID_VAL),
        .CTRL_MASK     (8'h01),
        .CTRL_RESET    (8'h00),
        .CTRL_PLS_MASK (8'h06),
        .CFG_MASK      (32'h0000_0007),
        .CFG_RESET     (32'h0000_0000),
        .CFG2_MASK     (FILL_MASK),
        .CFG2_RESET    (FILL_MASK),
        .EVT_MASK      (9'h17F),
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
        .cfg2            (cfg2),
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
