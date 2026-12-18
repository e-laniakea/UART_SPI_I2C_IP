`timescale 1ns/1ps
// =============================================================================
// Module  : uart_apb
// Purpose : AMBA APB3 wrapper for uart_core.
//   CTRL: [0] en, [1] tx_flush (WO), [2] rx_flush (WO), [3] loopback
//   CFG : [15:0] baud_div, [17:16] data_bits, [18] parity_en,
//         [19] parity_odd, [20] stop_bits, [31:24] baud_frac
//   EVT : [0] rx_timeout, [1] tx_ovf, [2] rx_ovf, [3] rx_udf,
//         [4] parity_err, [5] frame_err, [6] break_det
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module uart_apb #(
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

    input  wire        rxd,
    output wire        txd
);
    localparam [31:0] IP_ID_VAL = 32'h5541_0200; // "UA" v2.0

    wire        sync_rst_n;
    wire [7:0]  ctrl;
    wire [7:0]  ctrl_pulse;
    wire [31:0] cfg;
    wire [31:0] timeout_reg;
    wire        tx_wr_en;
    wire        rx_rd_en;
    wire [7:0]  rx_rd_data;

    wire        tx_busy, rx_busy;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [8:0]  evt_pulse;

    uart_core #(
        .FIFO_ADDR_W (FIFO_ADDR_W),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk             (clk),
        .rst_n           (sync_rst_n),
        .en              (ctrl[0]),
        .tx_fifo_flush   (ctrl_pulse[1]),
        .rx_fifo_flush   (ctrl_pulse[2]),
        .loopback_en     (ctrl[3]),
        .baud_div        (cfg[15:0]),
        .baud_frac       (cfg[31:24]),
        .data_bits       (cfg[17:16]),
        .parity_en       (cfg[18]),
        .parity_odd      (cfg[19]),
        .stop_bits       (cfg[20]),
        .timeout_cycles  (timeout_reg),
        .tx_wr_en        (tx_wr_en),
        .tx_wr_data      (pwdata[7:0]),
        .rx_rd_en        (rx_rd_en),
        .rx_rd_data      (rx_rd_data),
        .tx_busy         (tx_busy),
        .rx_busy         (rx_busy),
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
        .rxd             (rxd),
        .txd             (txd)
    );

    apb_reg_if #(
        .IP_ID         (IP_ID_VAL),
        .CTRL_MASK     (8'h09),
        .CTRL_RESET    (8'h00),
        .CTRL_PLS_MASK (8'h06),
        .CFG_MASK      (32'hFF1F_FFFF),
        .CFG_RESET     (32'h0003_001A),
        .CFG2_MASK     (32'h0000_0000),
        .CFG2_RESET    (32'h0000_0000),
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
        .cfg2            (),
        .timeout_reg     (timeout_reg),
        .tx_wr_en        (tx_wr_en),
        .rx_rd_en        (rx_rd_en),
        .activity        ({rx_busy, tx_busy}),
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
