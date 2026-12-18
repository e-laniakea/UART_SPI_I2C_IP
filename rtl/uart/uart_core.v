`timescale 1ns/1ps
// =============================================================================
// Module  : uart_core
// Purpose : Complete UART core integrating 16x fractional baud generator,
//           TX/RX engines, registered-output FWFT FIFOs, internal loopback,
//           and RX idle-line timeout (strictly gated by !rx_busy).
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module uart_core #(
    parameter FIFO_ADDR_W = 4,
    parameter SYNC_STAGES = 2
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire        loopback_en,
    input  wire [15:0] baud_div,
    input  wire [7:0]  baud_frac,
    input  wire [1:0]  data_bits,
    input  wire        parity_en,
    input  wire        parity_odd,
    input  wire        stop_bits,
    input  wire [31:0] timeout_cycles,

    // FIFO data path
    input  wire        tx_wr_en,
    input  wire [7:0]  tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Status & single-cycle event pulses
    output wire        tx_busy,
    output wire        rx_busy,
    output wire        tx_full,
    output wire        tx_empty,
    output wire        tx_almost_full,
    output wire        tx_almost_empty,
    output wire        rx_full,
    output wire        rx_empty,
    output wire        rx_almost_full,
    output wire        rx_almost_empty,
    output wire [15:0] tx_count,
    output wire [15:0] rx_count,
    output wire [8:0]  evt_pulse,  // [0]rx_to [1]tx_ovf [2]rx_ovf [4]par [5]frm [6]brk [8]fsm_err

    // Physical serial I/O
    input  wire        rxd,
    output wire        txd
);
    localparam CNT_W = FIFO_ADDR_W + 1;

    wire             tick_16x;
    wire             tx_pop;
    wire [7:0]       tx_fifo_dout;
    wire             tx_fifo_ovf;
    wire [CNT_W-1:0] tx_cnt_raw;

    wire             rx_valid;
    wire [7:0]       rx_byte;
    wire             rx_parity_err;
    wire             rx_frame_err;
    wire             rx_break_det;
    wire             rx_fifo_ovf;
    wire [CNT_W-1:0] rx_cnt_raw;
    wire             tx_fsm_err_p;
    wire             rx_fsm_err_p;

    wire rxd_sync;
    wire rxd_int = loopback_en ? txd : rxd_sync;

    sync_1bit #(
        .STAGES    (SYNC_STAGES),
        .RESET_VAL (1'b1)
    ) u_rxd_sync (
        .clk   (clk),
        .rst_n (rst_n),
        .din   (rxd),
        .dout  (rxd_sync)
    );

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    uart_baud_gen u_baud (
        .clk       (clk),
        .rst_n     (rst_n),
        .en        (en | tx_busy),
        .baud_div  (baud_div),
        .baud_frac (baud_frac),
        .tick_16x  (tick_16x)
    );

    sync_fifo #(
        .DATA_WIDTH (8),
        .ADDR_W     (FIFO_ADDR_W)
    ) u_tx_fifo (
        .clk          (clk),
        .rst_n        (rst_n),
        .flush        (tx_fifo_flush),
        .wr_en        (tx_wr_en),
        .din          (tx_wr_data),
        .rd_en        (tx_pop),
        .dout         (tx_fifo_dout),
        .full         (tx_full),
        .empty        (tx_empty),
        .almost_full  (tx_almost_full),
        .almost_empty (tx_almost_empty),
        .overflow     (tx_fifo_ovf),
        .underflow    (),
        .count        (tx_cnt_raw)
    );

    uart_tx u_tx (
        .clk        (clk),
        .rst_n      (rst_n),
        .en         (en),
        .tick_16x   (tick_16x),
        .data_bits  (data_bits),
        .parity_en  (parity_en),
        .parity_odd (parity_odd),
        .stop_bits  (stop_bits),
        .tx_start   (!tx_empty && !tx_fifo_flush),
        .tx_data    (tx_fifo_dout),
        .tx_pop     (tx_pop),
        .txd        (txd),
        .busy       (tx_busy),
        .fsm_err_p  (tx_fsm_err_p)
    );

    uart_rx u_rx (
        .clk        (clk),
        .rst_n      (rst_n),
        .en         (en),
        .tick_16x   (tick_16x),
        .data_bits  (data_bits),
        .parity_en  (parity_en),
        .parity_odd (parity_odd),
        .rxd_sync   (rxd_int),
        .rx_valid   (rx_valid),
        .rx_data    (rx_byte),
        .parity_err (rx_parity_err),
        .frame_err  (rx_frame_err),
        .break_det  (rx_break_det),
        .busy       (rx_busy),
        .fsm_err_p  (rx_fsm_err_p)
    );

    wire rx_fifo_wr = rx_valid && !rx_parity_err;

    sync_fifo #(
        .DATA_WIDTH (8),
        .ADDR_W     (FIFO_ADDR_W)
    ) u_rx_fifo (
        .clk          (clk),
        .rst_n        (rst_n),
        .flush        (rx_fifo_flush),
        .wr_en        (rx_fifo_wr),
        .din          (rx_byte),
        .rd_en        (rx_rd_en),
        .dout         (rx_rd_data),
        .full         (rx_full),
        .empty        (rx_empty),
        .almost_full  (rx_almost_full),
        .almost_empty (rx_almost_empty),
        .overflow     (rx_fifo_ovf),
        .underflow    (),
        .count        (rx_cnt_raw)
    );

    // Preloaded 32-bit down-counter for RX idle timeout (gated by !rx_busy)
    reg  [31:0] rx_idle_cnt;
    wire        idle_active = en && !rx_fifo_flush && !rx_empty && !rx_busy &&
                              !rx_valid && !rx_rd_en && (timeout_cycles != 32'd0);
    wire        rx_to_pulse = idle_active && (rx_idle_cnt <= 32'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_idle_cnt <= 32'd0;
        end else if (!idle_active || rx_to_pulse) begin
            rx_idle_cnt <= timeout_cycles;
        end else begin
            rx_idle_cnt <= rx_idle_cnt - 32'd1;
        end
    end

    assign evt_pulse = {
        (tx_fsm_err_p | rx_fsm_err_p),
        1'b0,
        rx_break_det,
        rx_frame_err,
        rx_parity_err,
        1'b0,
        rx_fifo_ovf,
        tx_fifo_ovf,
        rx_to_pulse
    };

endmodule
