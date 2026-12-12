`timescale 1ns/1ps
// =============================================================================
// Module : uart_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 UART core with reset bridge,
//          standardized CSR register map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and maskable interrupts.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-UART-001..010
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_apb_top #(
    parameter integer FIFO_DEPTH     = 16,
    parameter integer SYNC_STAGES    = 2,
    parameter integer RESET_SYNC_EN  = 1
) (
    input  wire        clk,
    input  wire        rst_n,

    // APB3 Slave Interface
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [7:0]  paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    output wire        irq,

    // Serial Physical Pins
    input  wire        rxd,
    output wire        txd
);
    localparam [31:0] IP_ID_VAL = 32'h5541_0100; // "UA" v1.0

    wire sync_rst_n, tx_wr_en, rx_rd_en;
    wire [5:0] ctrl;
    wire [31:0] cfg, timeout_reg;
    wire tx_flush_p, rx_flush_p, err_cnt_clr_p;
    wire [7:0] err_clr_p;
    wire [7:0]  rx_rd_data;

    wire        tx_busy, rx_busy;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [7:0]  err_status;
    wire [15:0] parity_err_cnt, frame_err_cnt;

    uart_core #(
        .FIFO_DEPTH  (FIFO_DEPTH),
        .SYNC_STAGES (SYNC_STAGES), .EXTENDED (1)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl[0]),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .loopback_en    (ctrl[3]),
        .err_cnt_clr    (err_cnt_clr_p),
        .baud_div       ({cfg[31],cfg[28:21],cfg[15:0]}),
        .data_bits      (cfg[17:16]),
        .parity_en      (cfg[18]),
        .parity_odd     (cfg[19]),
        .stop_bits      (cfg[20]),
        .timeout_cycles (timeout_reg),
        .tx_wr_en       (tx_wr_en),
        .tx_wr_data     (pwdata[7:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .tx_busy        (tx_busy),
        .rx_busy        (rx_busy),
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
        .parity_err_cnt (parity_err_cnt),
        .frame_err_cnt  (frame_err_cnt),
        .rxd            (rxd),
        .txd            (txd)
    );

    serial_apb_regs #(
        .IP_ID(IP_ID_VAL), .SYNC_STAGES(SYNC_STAGES), .RESET_SYNC_EN(RESET_SYNC_EN),
        .CTRL_MASK(6'h09), .CTRL_RESET(6'h00),
        .CFG_MASK(32'h9fffffff), .CFG_RESET(32'h0003001a)
    ) u_regs (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .sync_rst_n(sync_rst_n), .irq(irq), .ctrl(ctrl), .cfg(cfg), .timeout_reg(timeout_reg),
        .tx_flush_p(tx_flush_p), .rx_flush_p(rx_flush_p), .err_cnt_clr_p(err_cnt_clr_p),
        .err_clr_p(err_clr_p), .tx_wr_en(tx_wr_en), .rx_rd_en(rx_rd_en),
        .activity({rx_busy, tx_busy}), .irq_src6(err_status[6]),
        .tx_empty(tx_empty), .tx_full(tx_full), .tx_almost_empty(tx_almost_empty),
        .tx_almost_full(tx_almost_full), .rx_empty(rx_empty), .rx_full(rx_full),
        .rx_almost_empty(rx_almost_empty), .rx_almost_full(rx_almost_full),
        .tx_count(tx_count), .rx_count(rx_count), .err_status(err_status),
        .err_counts({frame_err_cnt, parity_err_cnt}), .rx_data({24'd0, rx_rd_data})
    );
endmodule
