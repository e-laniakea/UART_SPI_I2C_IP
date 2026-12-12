`timescale 1ns/1ps
// =============================================================================
// Module : i2c_master_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 I2C Master core with reset
//          synchronizer, unified CSR map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and split open-drain I2C pins.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-I2CM-001..011
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module i2c_master_apb_top #(
    parameter integer FIFO_DEPTH    = 16,
    parameter integer SYNC_STAGES   = 2,
    parameter integer FILTER_STAGES = 3,
    parameter integer RESET_SYNC_EN = 1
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

    // Split open-drain I2C pins
    input  wire        scl_i,
    output wire        scl_o,
    output wire        scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output wire        sda_oe_n
);
    localparam [31:0] IP_ID_VAL = 32'h4932_0100; // "I2" v1.0

    wire sync_rst_n, tx_wr_en, rx_rd_en;
    wire [5:0] ctrl;
    wire [31:0] cfg, timeout_reg;
    wire tx_flush_p, rx_flush_p, err_cnt_clr_p;
    wire [7:0] err_clr_p;
    wire [7:0]  rx_rd_data;

    wire        busy, bus_active;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [7:0]  err_status;
    wire [15:0] nack_err_cnt, timeout_err_cnt;

    // An explicit recovery request never displaces a queued transfer.
    wire clear_bus = psel && penable && pready && pwrite && paddr[7:2] == 6'h01 &&
                     pwdata[6] && pwdata[0] && !pwdata[1] && !tx_flush_p &&
                     !busy && tx_empty;

    i2c_master_core #(
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .FILTER_STAGES (FILTER_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl[0]),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .err_cnt_clr    (err_cnt_clr_p),
        .stop_on_nack   (ctrl[5]),
        .prescale       (cfg[15:0]),
        .timeout_cycles (timeout_reg),
        .tx_wr_en       (tx_wr_en || clear_bus),
        .tx_wr_data     (clear_bus ? 16'h2000 : pwdata[15:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .busy           (busy),
        .bus_active     (bus_active),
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
        .nack_err_cnt   (nack_err_cnt),
        .timeout_err_cnt(timeout_err_cnt),
        .scl_i          (scl_i),
        .scl_o          (scl_o),
        .scl_oe_n       (scl_oe_n),
        .sda_i          (sda_i),
        .sda_o          (sda_o),
        .sda_oe_n       (sda_oe_n)
    );

    serial_apb_regs #(
        .IP_ID(IP_ID_VAL), .SYNC_STAGES(SYNC_STAGES), .RESET_SYNC_EN(RESET_SYNC_EN),
        .CTRL_MASK(6'h21), .CTRL_RESET(6'h20),
        .CFG_MASK(32'h0000ffff), .CFG_RESET(32'h0000007c)
    ) u_regs (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .sync_rst_n(sync_rst_n), .irq(irq), .ctrl(ctrl), .cfg(cfg), .timeout_reg(timeout_reg),
        .tx_flush_p(tx_flush_p), .rx_flush_p(rx_flush_p), .err_cnt_clr_p(err_cnt_clr_p),
        .err_clr_p(err_clr_p), .tx_wr_en(tx_wr_en), .rx_rd_en(rx_rd_en),
        .activity({bus_active, busy}), .irq_src6(~busy),
        .tx_empty(tx_empty), .tx_full(tx_full), .tx_almost_empty(tx_almost_empty),
        .tx_almost_full(tx_almost_full), .rx_empty(rx_empty), .rx_full(rx_full),
        .rx_almost_empty(rx_almost_empty), .rx_almost_full(rx_almost_full),
        .tx_count(tx_count), .rx_count(rx_count), .err_status(err_status),
        .err_counts({timeout_err_cnt, nack_err_cnt}), .rx_data({24'd0, rx_rd_data})
    );
endmodule
