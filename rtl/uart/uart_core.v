`timescale 1ns/1ps
// =============================================================================
// Module : uart_core
// Purpose: Complete UART core integrating 16x baud generator, safe-FSM TX/RX,
//          TX/RX synchronous FWFT FIFOs, internal BIT loopback, RX idle
//          timeout detection, error counters, and sticky W1C error status.
// Requirements: REQ-UART-001..010
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_core #(
    parameter integer FIFO_DEPTH  = 16,
    parameter integer SYNC_STAGES = 2,
    parameter integer EXTENDED = 0    // 1: baud_div = {strict RX, fraction, D}
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire        loopback_en,
    input  wire        err_cnt_clr,
    input  wire [15+9*EXTENDED:0] baud_div,
    input  wire [1:0]  data_bits,
    input  wire        parity_en,
    input  wire        parity_odd,
    input  wire        stop_bits,
    input  wire [31:0] timeout_cycles,

    // Data path
    input  wire        tx_wr_en,
    input  wire [7:0]  tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Live status & sticky error interface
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

    input  wire [7:0]  err_clr,     // W1C: [0]par [1]frm [2]brk [3]tx_ovf [4]rx_ovf [5]rx_udf [6]rx_to [7]fsm
    output reg  [7:0]  err_status,
    output reg  [15:0] parity_err_cnt,
    output reg  [15:0] frame_err_cnt,

    // Physical serial I/O
    input  wire        rxd,
    output wire        txd
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);

    wire        tick_16x;
    wire        tx_pop;
    wire [7:0]  tx_fifo_dout;
    wire        tx_fifo_ovf;
    wire [CNT_W-1:0] tx_cnt_raw;

    wire        rx_valid;
    wire [7:0]  rx_byte;
    wire        rx_parity_err;
    wire        rx_frame_err;
    wire        rx_break_det;
    wire        rx_fifo_ovf;
    wire        rx_fifo_udf;
    wire [CNT_W-1:0] rx_cnt_raw;

    wire        tx_fsm_err;
    wire        rx_fsm_err;
    // Only the external pin crosses into clk. Keep TXD and the BIT selector
    // on timed, synchronous paths after the input synchronizer.
    wire        rxd_sync;
    wire        rxd_int = loopback_en ? txd : rxd_sync;
    do254_sync_ff #(
        .WIDTH (1), .STAGES (SYNC_STAGES), .RESET_VAL (1)
    ) u_rxd_sync (
        .clk (clk), .rst_n (rst_n), .din (rxd), .dout (rxd_sync)
    );

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    wire [24:0] timing_cfg = baud_div;
    wire check_two = timing_cfg[24] && stop_bits;
    uart_baud_gen #(.FRACTIONAL(1)) u_baud (
        .clk      (clk),
        .rst_n    (rst_n),
        .en       (en | tx_busy), // finish the current frame on disable
        .baud_div (timing_cfg[23:0]),
        .tick_16x (tick_16x)
    );

    do254_sync_fifo #(
        .DATA_WIDTH (8),
        .DEPTH      (FIFO_DEPTH)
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
        .clk           (clk),
        .rst_n         (rst_n),
        .en            (en),
        .tick_16x      (tick_16x),
        .data_bits     (data_bits),
        .parity_en     (parity_en),
        .parity_odd    (parity_odd),
        .stop_bits     (stop_bits),
        .tx_start      (!tx_empty && !tx_fifo_flush),
        .tx_data       (tx_fifo_dout),
        .tx_pop        (tx_pop),
        .txd           (txd),
        .busy          (tx_busy),
        .fsm_err_pulse (tx_fsm_err)
    );

    uart_rx #(
        .RXD_SYNCED (1), .EXTENDED (1)
    ) u_rx (
        .clk           (clk),
        .rst_n         (rst_n),
        .en            (en),
        .tick_16x      (tick_16x),
        .data_bits     ({check_two,data_bits}),
        .parity_en     (parity_en),
        .parity_odd    (parity_odd),
        .rxd           (rxd_int),
        .rx_valid      (rx_valid),
        .rx_data       (rx_byte),
        .parity_err    (rx_parity_err),
        .frame_err     (rx_frame_err),
        .break_det     (rx_break_det),
        .busy          (rx_busy),
        .fsm_err_pulse (rx_fsm_err)
    );

    wire rx_fifo_wr = rx_valid && !rx_parity_err;

    do254_sync_fifo #(
        .DATA_WIDTH (8),
        .DEPTH      (FIFO_DEPTH)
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
        .underflow    (rx_fifo_udf),
        .count        (rx_cnt_raw)
    );

    // RX idle timeout: fires when RX FIFO is non-empty without new RX data or reads
    reg [31:0] rx_idle_cnt;
    wire       count_idle = en && !rx_fifo_flush && !rx_empty &&
                            !rx_valid && !rx_rd_en && (timeout_cycles != 32'd0);
    wire [31:0] idle_next = rx_idle_cnt + 32'd1;
    wire       rx_to_pulse = count_idle && (idle_next >= timeout_cycles);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            rx_idle_cnt <= 32'd0;
        else if (!count_idle || rx_to_pulse)
            rx_idle_cnt <= 32'd0;
        else
            rx_idle_cnt <= idle_next;
    end

    // Sticky W1C error flags & saturating 16-bit error counters
    wire [7:0] err_events = {
        (tx_fsm_err | rx_fsm_err),
        rx_to_pulse,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf,
        rx_break_det,
        rx_frame_err,
        rx_parity_err
    };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            err_status     <= 8'd0;
            parity_err_cnt <= 16'd0;
            frame_err_cnt  <= 16'd0;
        end else begin
            err_status <= (err_status & ~err_clr) | err_events;

            if (err_cnt_clr) begin
                parity_err_cnt <= 16'd0;
                frame_err_cnt  <= 16'd0;
            end else begin
                if (rx_parity_err && (parity_err_cnt != 16'hFFFF))
                    parity_err_cnt <= parity_err_cnt + 16'd1;
                if (rx_frame_err && (frame_err_cnt != 16'hFFFF))
                    frame_err_cnt <= frame_err_cnt + 16'd1;
            end
        end
    end

endmodule
