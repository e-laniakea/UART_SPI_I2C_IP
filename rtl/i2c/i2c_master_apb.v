`timescale 1ns/1ps
// =============================================================================
// Module  : i2c_master_apb
// Purpose : AMBA APB3 wrapper for i2c_master_core.
//   CTRL: [0] en, [1] tx_flush (WO), [2] rx_flush (WO), [4] stop_on_nack,
//         [5] bus_clear (WO pulse)
//   CFG : [15:0] low_half, [31:16] high_half (default 250/250 = 100k @ 100MHz)
//   EVT : [0] xfer_done, [1] tx_ovf, [2] rx_ovf, [3] rx_udf,
//         [4] nack, [5] arb_lost, [6] bus_timeout, [7] bad_cmd
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module i2c_master_apb #(
    parameter FIFO_ADDR_W   = 4,
    parameter SYNC_STAGES   = 2,
    parameter FILTER_STAGES = 3,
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

    input  wire        scl_i,
    output wire        scl_o,
    output wire        scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output wire        sda_oe_n
);
    localparam [31:0] IP_ID_VAL = 32'h4932_0200; // "I2" v2.0

    wire        sync_rst_n;
    wire [7:0]  ctrl;
    wire [7:0]  ctrl_pulse;
    wire [31:0] cfg;
    wire [31:0] timeout_reg;
    wire        tx_wr_en;
    wire        rx_rd_en;
    wire [7:0]  rx_rd_data;

    wire        busy, bus_busy;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [8:0]  evt_pulse;

    i2c_master_core #(
        .FIFO_ADDR_W   (FIFO_ADDR_W),
        .SYNC_STAGES   (SYNC_STAGES),
        .FILTER_STAGES (FILTER_STAGES)
    ) u_core (
        .clk             (clk),
        .rst_n           (sync_rst_n),
        .en              (ctrl[0]),
        .tx_fifo_flush   (ctrl_pulse[1]),
        .rx_fifo_flush   (ctrl_pulse[2]),
        .stop_on_nack    (ctrl[4]),
        .bus_clear_req   (ctrl_pulse[5]),
        .low_half        (cfg[15:0]),
        .high_half       (cfg[31:16]),
        .timeout_cycles  (timeout_reg),
        .tx_wr_en        (tx_wr_en),
        .tx_wr_data      (pwdata[15:0]),
        .rx_rd_en        (rx_rd_en),
        .rx_rd_data      (rx_rd_data),
        .busy            (busy),
        .bus_busy        (bus_busy),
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
        .scl_i           (scl_i),
        .scl_o           (scl_o),
        .scl_oe_n        (scl_oe_n),
        .sda_i           (sda_i),
        .sda_o           (sda_o),
        .sda_oe_n        (sda_oe_n)
    );

    apb_reg_if #(
        .IP_ID         (IP_ID_VAL),
        .CTRL_MASK     (8'h11),
        .CTRL_RESET    (8'h10),
        .CTRL_PLS_MASK (8'h26),
        .CFG_MASK      (32'hFFFF_FFFF),
        .CFG_RESET     (32'h00FA_00FA),
        .CFG2_MASK     (32'h0000_0000),
        .CFG2_RESET    (32'h0000_0000),
        .EVT_MASK      (9'h1FF),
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
        .activity        ({bus_busy, busy}),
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
        .rx_data         ({24'd0, rx_rd_data}),
        .evt_pulse       (evt_pulse)
    );

endmodule
