`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : i2c_master_core
// Purpose : Frequency-independent Multi-Master I2C Master core.
//           - Single preloaded 16-bit down-counter (zero 50 MHz hardcoding):
//               low_half  = cycles per half of tLOW  (tLOW  = 2 * low_half)
//               high_half = cycles per half of tHIGH (tHIGH = 2 * high_half)
//             tHD;STA & tSU;STO = tHIGH; tSU;STA & tBUF = tLOW.
//             Works accurately at 50/100/125/200+ MHz for 100k/400k/1M modes.
//           - Full multi-master clock sync & arbitration (TX bits, Read-ACK,
//             both high phases qphase=1 & qphase=2, and bounded STOP release).
//           - Dedicated bus_clear_req (up to 9 SCL pulses + STOP) without
//             stuffing magic tokens into TX FIFO.
//           - Preloaded 32-bit down-counter watchdog (no double carry chain).
//           - Registered-output FWFT FIFOs & split open-drain I/O.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module i2c_master_core #(
    parameter FIFO_ADDR_W   = 4,
    parameter SYNC_STAGES   = 2,
    parameter FILTER_STAGES = 3
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire        stop_on_nack,
    input  wire        bus_clear_req,
    input  wire [15:0] low_half,       // Cycles per half of tLOW
    input  wire [15:0] high_half,      // Cycles per half of tHIGH
    input  wire [31:0] timeout_cycles, // Bus/stretch hang watchdog (0 = off)

    // Command/Data FIFO interface
    // tx_wr_data = {3'b000, nack_on_rd[12], stop[11], write[10], read[9], start[8], data[7:0]}
    input  wire        tx_wr_en,
    input  wire [15:0] tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Status & single-cycle event pulses
    output wire        busy,
    output wire        bus_busy,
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
    output wire [8:0]  evt_pulse, // [0]done [1]tx_ovf [2]rx_ovf [4]nack [5]arb [6]timeout [7]bad_cmd [8]fsm_err

    // Split open-drain physical pins (oe_n = 0 drives 0; oe_n = 1 releases to Z)
    input  wire        scl_i,
    output wire        scl_o,
    output reg         scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output reg         sda_oe_n
);
    localparam CNT_W      = FIFO_ADDR_W + 1;
    localparam FB_LAT     = SYNC_STAGES + FILTER_STAGES;
    localparam [15:0] MIN_HALF = FB_LAT + 2;
    localparam [15:0] FB_A     = (FB_LAT + 1) / 2;
    localparam [15:0] FB_B     = FB_LAT / 2;

    localparam [11:0] ST_IDLE      = 12'b0000_0000_0001;
    localparam [11:0] ST_START_A   = 12'b0000_0000_0010;
    localparam [11:0] ST_START_B   = 12'b0000_0000_0100;
    localparam [11:0] ST_TX_BIT    = 12'b0000_0000_1000;
    localparam [11:0] ST_TX_ACK    = 12'b0000_0001_0000;
    localparam [11:0] ST_RX_BIT    = 12'b0000_0010_0000;
    localparam [11:0] ST_RX_ACK    = 12'b0000_0100_0000;
    localparam [11:0] ST_HOLD      = 12'b0000_1000_0000;
    localparam [11:0] ST_STOP_A    = 12'b0001_0000_0000;
    localparam [11:0] ST_STOP_B    = 12'b0010_0000_0000;
    localparam [11:0] ST_STOP_WAIT = 12'b0100_0000_0000;
    localparam [11:0] ST_BUF       = 12'b1000_0000_0000;

    assign scl_o = 1'b0;
    assign sda_o = 1'b0;

    // Input synchronization & consensus glitch filtering
    wire scl_sync, sda_sync;
    wire scl_f, sda_f;

    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b1)) u_scl_sync (
        .clk(clk), .rst_n(rst_n), .din(scl_i), .dout(scl_sync)
    );
    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b1)) u_sda_sync (
        .clk(clk), .rst_n(rst_n), .din(sda_i), .dout(sda_sync)
    );
    glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1'b1)) u_scl_flt (
        .clk(clk), .rst_n(rst_n), .din(scl_sync), .dout(scl_f)
    );
    glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1'b1)) u_sda_flt (
        .clk(clk), .rst_n(rst_n), .din(sda_sync), .dout(sda_f)
    );

    localparam [3:0] MON_ARM_VAL = FB_LAT + 2;
    reg scl_prev, sda_prev;
    reg [3:0] mon_arm_cnt;
    wire mon_armed = (mon_arm_cnt == 4'd0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scl_prev    <= 1'b1;
            sda_prev    <= 1'b1;
            mon_arm_cnt <= MON_ARM_VAL;
        end else begin
            scl_prev <= scl_f;
            sda_prev <= sda_f;
            if (mon_arm_cnt != 4'd0) begin
                mon_arm_cnt <= mon_arm_cnt - 4'd1;
            end
        end
    end

    wire start_det = mon_armed && scl_f && scl_prev &&  sda_prev && !sda_f;
    wire stop_det  = mon_armed && scl_f && scl_prev && !sda_prev &&  sda_f;

    // FIFOs
    reg         tx_pop;
    reg         rx_push;
    reg  [7:0]  rx_push_data;

    wire [15:0]      tx_fifo_dout;
    wire             tx_fifo_ovf;
    wire             rx_fifo_ovf;
    wire [CNT_W-1:0] tx_cnt_raw;
    wire [CNT_W-1:0] rx_cnt_raw;

    sync_fifo #(
        .DATA_WIDTH (16),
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

    sync_fifo #(
        .DATA_WIDTH (8),
        .ADDR_W     (FIFO_ADDR_W)
    ) u_rx_fifo (
        .clk          (clk),
        .rst_n        (rst_n),
        .flush        (rx_fifo_flush),
        .wr_en        (rx_push),
        .din          (rx_push_data),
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

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    // Main FSM state & datapath registers
    `ATTR_FSM_SAFE
    reg [11:0] state;
    reg [1:0]  qphase;
    reg [15:0] cnt;
    reg [2:0]  bit_cnt;
    reg [7:0]  tx_shift;
    reg [7:0]  rx_shift;
    reg        cmd_read;
    reg        cmd_write;
    reg        cmd_stop;
    reg        cmd_nack_rd;
    reg        orig_cmd_stop;
    reg        purge_txn;
    reg        in_txn;
    reg        cleanup;
    reg        clearing;
    reg        clear_done;
    reg [3:0]  clear_count;

    reg        nack_p;
    reg        arb_lost_p;
    reg        timeout_p;
    reg        bad_cmd_p;
    reg        fsm_err_p;

    // Clamped, precomputed zero-based reload values (latched on command start).
    // Since MIN_HALF = FB_LAT + 2, hh_eff > FB_A + 1 and hh_eff > FB_B + 1 always hold.
    wire [15:0] lh_eff = (low_half  < MIN_HALF) ? MIN_HALF : low_half;
    wire [15:0] hh_eff = (high_half < MIN_HALF) ? MIN_HALF : high_half;
    wire [15:0] next_t_low = lh_eff - 16'd1;
    wire [15:0] next_t_hi1 = hh_eff - FB_A - 16'd1;
    wire [15:0] next_t_hi2 = hh_eff - FB_B - 16'd1;
    wire [15:0] next_t_sta = {hh_eff[14:0], 1'b0} - 16'd1;
    wire [15:0] next_t_buf = {lh_eff[14:0], 1'b0} - 16'd1;

    reg [15:0] t_low_q, t_hi1_q, t_hi2_q, t_sta_q, t_buf_q;

    // Bus ownership monitor
    reg bus_busy_r;
    reg recoverable;
    assign bus_busy = bus_busy_r;

    wire expired;
    wire owned_fault = in_txn && (!en || expired);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bus_busy_r  <= 1'b0;
            recoverable <= 1'b0;
        end else begin
            if (owned_fault) begin
                recoverable <= 1'b1;
            end
            if (start_det) begin
                bus_busy_r  <= 1'b1;
                recoverable <= 1'b0;
            end else if (stop_det) begin
                bus_busy_r  <= 1'b0;
                recoverable <= 1'b0;
            end else if (bus_clear_req && recoverable && scl_f && sda_f) begin
                bus_busy_r  <= 1'b0;
                recoverable <= 1'b0;
            end
        end
    end

    assign busy = (state != ST_IDLE) || in_txn || (en && purge_txn && !tx_empty);

    reg busy_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) busy_d <= 1'b0;
        else        busy_d <= busy;
    end
    wire xfer_done_p = busy_d && !busy;

    wire cmd_invalid = (|tx_fifo_dout[15:13]) || (&tx_fifo_dout[10:9]) ||
                       !(|tx_fifo_dout[11:8]) || (tx_fifo_dout[12] && !tx_fifo_dout[9]);
    wire bit_state   = (state == ST_TX_BIT) || (state == ST_RX_BIT) ||
                       (state == ST_TX_ACK) || (state == ST_RX_ACK);

    wire peer_fall    = !clearing && scl_prev && !scl_f && ((qphase == 2'd1) || (qphase == 2'd2));
    wire sample_sda   = peer_fall ? sda_prev : sda_f;
    wire peer_restart = in_txn && start_det;
    wire start_wait   = !scl_f || !sda_f || (!in_txn && bus_busy_r);

    wire waiting = ((state == ST_START_A) && scl_oe_n && start_wait && !peer_restart) ||
                   (bit_state && (qphase == 2'd1) && !scl_f && !peer_fall) ||
                   ((state == ST_HOLD) && tx_empty) ||
                   ((state == ST_STOP_B) && !scl_f);

    // Preloaded 32-bit down-counter watchdog (recovery always bounded at 50k clks)
    reg  [31:0] wd_cnt;
    wire        recovering = clearing || cleanup;
    wire        wd_en      = (timeout_cycles != 32'd0) || recovering;
    wire [31:0] wd_reload  = (timeout_cycles != 32'd0) ? timeout_cycles : 32'd50000;
    assign      expired    = waiting && wd_en && (wd_cnt <= 32'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wd_cnt <= 32'd50000;
        end else if (!waiting || !wd_en || expired) begin
            wd_cnt <= wd_reload;
        end else begin
            wd_cnt <= wd_cnt - 32'd1;
        end
    end

    wire state_active_valid = (state == ST_START_A) || (state == ST_START_B) ||
                              (state == ST_TX_BIT)  || (state == ST_TX_ACK)  ||
                              (state == ST_RX_BIT)  || (state == ST_RX_ACK)  ||
                              (state == ST_HOLD)    || (state == ST_STOP_A)  ||
                              (state == ST_STOP_B)  || (state == ST_STOP_WAIT) ||
                              (state == ST_BUF);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            qphase        <= 2'd0;
            cnt           <= 16'd0;
            bit_cnt       <= 3'd0;
            tx_shift      <= 8'd0;
            rx_shift      <= 8'd0;
            cmd_read      <= 1'b0;
            cmd_write     <= 1'b0;
            cmd_stop      <= 1'b0;
            cmd_nack_rd   <= 1'b0;
            orig_cmd_stop <= 1'b0;
            purge_txn     <= 1'b0;
            in_txn        <= 1'b0;
            cleanup       <= 1'b0;
            clearing      <= 1'b0;
            clear_done    <= 1'b0;
            clear_count   <= 4'd0;
            t_low_q       <= MIN_HALF - 16'd1;
            t_hi1_q       <= 16'd2;
            t_hi2_q       <= 16'd2;
            t_sta_q       <= {MIN_HALF[14:0], 1'b0} - 16'd1;
            t_buf_q       <= {MIN_HALF[14:0], 1'b0} - 16'd1;
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            rx_push_data  <= 8'd0;
            scl_oe_n      <= 1'b1;
            sda_oe_n      <= 1'b1;
            nack_p        <= 1'b0;
            arb_lost_p    <= 1'b0;
            timeout_p     <= 1'b0;
            bad_cmd_p     <= 1'b0;
            fsm_err_p     <= 1'b0;
        end else begin
            tx_pop     <= 1'b0;
            rx_push    <= 1'b0;
            nack_p     <= 1'b0;
            arb_lost_p <= 1'b0;
            timeout_p  <= 1'b0;
            bad_cmd_p  <= 1'b0;
            fsm_err_p  <= 1'b0;

            if (tx_fifo_flush) begin
                purge_txn <= 1'b0;
            end

            if (state_active_valid && (!en || expired)) begin
                if (!en) begin
                    // Immediate open-drain release on disable
                    state     <= ST_IDLE;
                    in_txn    <= 1'b0;
                    purge_txn <= 1'b0;
                    cleanup   <= 1'b0;
                    clearing  <= 1'b0;
                    scl_oe_n  <= 1'b1;
                    sda_oe_n  <= 1'b1;
                end else begin
                    timeout_p <= !cleanup || orig_cmd_stop;
                    if (state == ST_HOLD) begin
                        cleanup  <= 1'b1;
                        sda_oe_n <= 1'b0;
                        cnt      <= t_low_q;
                        state    <= ST_STOP_A;
                    end else begin
                        purge_txn <= !orig_cmd_stop && !tx_empty;
                        in_txn    <= 1'b0;
                        cleanup   <= 1'b0;
                        clearing  <= 1'b0;
                        scl_oe_n  <= 1'b1;
                        sda_oe_n  <= 1'b1;
                        state     <= ST_IDLE;
                    end
                end
            end else case (state)
                ST_IDLE, ST_HOLD: begin
                    qphase  <= 2'd0;
                    bit_cnt <= 3'd0;
                    if (state == ST_IDLE) begin
                        scl_oe_n <= 1'b1;
                        sda_oe_n <= 1'b1;
                        in_txn   <= 1'b0;
                        cleanup  <= 1'b0;
                        clearing <= 1'b0;
                    end

                    // Explicit bus-clear pulse (idle & empty FIFO only, never interrupts peer)
                    if (bus_clear_req && (state == ST_IDLE)) begin
                        if (!en || !tx_empty || tx_fifo_flush || !scl_f ||
                            (bus_busy_r && !recoverable)) begin
                            bad_cmd_p <= 1'b1;
                        end else begin
                            t_low_q       <= next_t_low;
                            t_hi1_q       <= next_t_hi1;
                            t_hi2_q       <= next_t_hi2;
                            t_sta_q       <= next_t_sta;
                            t_buf_q       <= next_t_buf;
                            clearing      <= 1'b1;
                            clear_count   <= 4'd0;
                            clear_done    <= 1'b0;
                            orig_cmd_stop <= 1'b1;
                            in_txn        <= 1'b1;
                            scl_oe_n      <= 1'b0;
                            sda_oe_n      <= 1'b1;
                            qphase        <= 2'd3;
                            cnt           <= next_t_low;
                            state         <= ST_TX_BIT;
                        end
                    end else if (bus_clear_req) begin
                        bad_cmd_p <= 1'b1;
                    end else if (!en || tx_fifo_flush || tx_empty) begin
                        purge_txn <= 1'b0;
                    end else if (!tx_pop) begin
                        tx_pop        <= 1'b1;
                        t_low_q       <= next_t_low;
                        t_hi1_q       <= next_t_hi1;
                        t_hi2_q       <= next_t_hi2;
                        t_sta_q       <= next_t_sta;
                        t_buf_q       <= next_t_buf;
                        tx_shift      <= tx_fifo_dout[7:0];
                        cmd_read      <= tx_fifo_dout[9];
                        cmd_write     <= tx_fifo_dout[10];
                        cmd_stop      <= tx_fifo_dout[11];
                        orig_cmd_stop <= tx_fifo_dout[11];
                        cmd_nack_rd   <= tx_fifo_dout[12];

                        if (purge_txn) begin
                            if (tx_fifo_dout[11]) begin
                                purge_txn <= 1'b0;
                            end
                        end else if (cmd_invalid || ((state == ST_IDLE) && !tx_fifo_dout[8])) begin
                            bad_cmd_p <= 1'b1;
                            if (state == ST_HOLD) begin
                                sda_oe_n      <= 1'b0;
                                orig_cmd_stop <= 1'b1;
                                cleanup       <= 1'b1;
                                cnt           <= next_t_low;
                                state         <= ST_STOP_A;
                            end
                        end else if (tx_fifo_dout[8]) begin
                            sda_oe_n <= 1'b1;
                            cnt      <= (state == ST_HOLD) ? next_t_low : next_t_buf;
                            state    <= ST_START_A;
                        end else if (tx_fifo_dout[10]) begin
                            sda_oe_n <= tx_fifo_dout[7];
                            cnt      <= next_t_low;
                            state    <= ST_TX_BIT;
                        end else if (tx_fifo_dout[9]) begin
                            sda_oe_n <= 1'b1;
                            cnt      <= next_t_low;
                            state    <= ST_RX_BIT;
                        end else begin
                            sda_oe_n <= 1'b0;
                            cnt      <= next_t_low;
                            state    <= ST_STOP_A;
                        end
                    end
                end

                ST_START_A: begin
                    if (!scl_oe_n) begin
                        // ReSTART: finish tLOW with SDA released before releasing SCL
                        if (cnt == 16'd0) begin
                            scl_oe_n <= 1'b1;
                            cnt      <= t_buf_q;
                        end else begin
                            cnt <= cnt - 16'd1;
                        end
                    end else if (start_wait && !peer_restart) begin
                        cnt <= t_buf_q;
                    end else if (peer_restart || (cnt == 16'd0)) begin
                        sda_oe_n <= 1'b0;
                        in_txn   <= 1'b1;
                        cnt      <= t_sta_q;
                        state    <= ST_START_B;
                    end else begin
                        cnt <= cnt - 16'd1;
                    end
                end

                ST_START_B: begin
                    if (scl_oe_n) begin
                        // Hold START for tHD;STA (or sync if a faster peer pulls SCL low)
                        if (!scl_f || (cnt == 16'd0)) begin
                            scl_oe_n <= 1'b0;
                            cnt      <= t_low_q;
                        end else begin
                            cnt <= cnt - 16'd1;
                        end
                    end else begin
                        if (cnt == 16'd0) begin
                            qphase <= 2'd0;
                            cnt    <= t_low_q;
                            if (cmd_write) begin
                                sda_oe_n <= tx_shift[7];
                                state    <= ST_TX_BIT;
                            end else if (cmd_read) begin
                                sda_oe_n <= 1'b1;
                                state    <= ST_RX_BIT;
                            end else if (cmd_stop) begin
                                sda_oe_n <= 1'b0;
                                state    <= ST_STOP_A;
                            end else begin
                                sda_oe_n <= 1'b1;
                                state    <= ST_HOLD;
                            end
                        end else begin
                            cnt <= cnt - 16'd1;
                        end
                    end
                end

                // Unified 4-phase bit engine (TX, RX, ACK, and 9-pulse bus clear)
                ST_TX_BIT, ST_TX_ACK, ST_RX_BIT, ST_RX_ACK: begin
                    case (qphase)
                        2'd0: begin
                            // Second half of tLOW: data setup before releasing SCL
                            if (cnt == 16'd0) begin
                                scl_oe_n <= 1'b1;
                                qphase   <= 2'd1;
                                cnt      <= t_hi1_q;
                            end else begin
                                cnt <= cnt - 16'd1;
                            end
                        end

                        2'd1: begin
                            // First half of tHIGH: wait for SCL rise (clock stretch), then sample
                            if (!scl_f && !peer_fall) begin
                                cnt <= t_hi1_q;
                            end else if (peer_fall || (cnt == 16'd0)) begin
                                if (clearing) begin
                                    clear_count <= clear_count + 4'd1;
                                    clear_done  <= sda_f;
                                    qphase      <= 2'd2;
                                    cnt         <= t_hi2_q;
                                end else if (((state == ST_TX_BIT) || (state == ST_RX_ACK)) &&
                                             sda_oe_n && !sample_sda) begin
                                    // Multi-master arbitration lost
                                    arb_lost_p <= 1'b1;
                                    purge_txn  <= !orig_cmd_stop && !tx_empty;
                                    in_txn     <= 1'b0;
                                    scl_oe_n   <= 1'b1;
                                    sda_oe_n   <= 1'b1;
                                    state      <= ST_IDLE;
                                end else begin
                                    if (state == ST_RX_BIT) begin
                                        rx_shift <= {rx_shift[6:0], sample_sda};
                                    end else if ((state == ST_TX_ACK) && sample_sda) begin
                                        nack_p <= 1'b1;
                                        if (stop_on_nack) begin
                                            cmd_stop  <= 1'b1;
                                            purge_txn <= !orig_cmd_stop && !tx_empty;
                                        end
                                    end

                                    if (peer_fall) begin
                                        scl_oe_n <= 1'b0;
                                        qphase   <= 2'd3;
                                        cnt      <= t_low_q;
                                    end else begin
                                        qphase <= 2'd2;
                                        cnt    <= t_hi2_q;
                                    end
                                end
                            end else begin
                                cnt <= cnt - 16'd1;
                            end
                        end

                        2'd2: begin
                            // Second half of tHIGH: continue monitoring arbitration until SCL falls
                            if (!clearing && ((state == ST_TX_BIT) || (state == ST_RX_ACK)) &&
                                sda_oe_n && scl_f && !sda_f) begin
                                arb_lost_p <= 1'b1;
                                purge_txn  <= !orig_cmd_stop && !tx_empty;
                                in_txn     <= 1'b0;
                                scl_oe_n   <= 1'b1;
                                sda_oe_n   <= 1'b1;
                                state      <= ST_IDLE;
                            end else if (peer_fall || (cnt == 16'd0)) begin
                                if (clearing && !clear_done && (clear_count == 4'd9)) begin
                                    timeout_p <= 1'b1;
                                    clearing  <= 1'b0;
                                    in_txn    <= 1'b0;
                                    scl_oe_n  <= 1'b1;
                                    sda_oe_n  <= 1'b1;
                                    state     <= ST_IDLE;
                                end else begin
                                    scl_oe_n <= 1'b0;
                                    qphase   <= 2'd3;
                                    cnt      <= t_low_q;
                                end
                            end else begin
                                cnt <= cnt - 16'd1;
                            end
                        end

                        default: begin // 2'd3: first half of tLOW (data hold -> shift)
                            if (cnt == 16'd0) begin
                                qphase <= 2'd0;
                                cnt    <= t_low_q;
                                if (clearing) begin
                                    if (clear_done) begin
                                        sda_oe_n <= 1'b0;
                                        state    <= ST_STOP_A;
                                    end
                                end else if (state == ST_TX_BIT) begin
                                    if (bit_cnt == 3'd7) begin
                                        sda_oe_n <= 1'b1;
                                        state    <= ST_TX_ACK;
                                    end else begin
                                        tx_shift <= {tx_shift[6:0], 1'b0};
                                        sda_oe_n <= tx_shift[6];
                                        bit_cnt  <= bit_cnt + 3'd1;
                                    end
                                end else if (state == ST_RX_BIT) begin
                                    if (bit_cnt == 3'd7) begin
                                        rx_push      <= 1'b1;
                                        rx_push_data <= rx_shift;
                                        sda_oe_n     <= cmd_nack_rd;
                                        state        <= ST_RX_ACK;
                                    end else begin
                                        bit_cnt <= bit_cnt + 3'd1;
                                    end
                                end else begin
                                    if (cmd_stop) begin
                                        sda_oe_n <= 1'b0;
                                        state    <= ST_STOP_A;
                                    end else begin
                                        sda_oe_n <= 1'b1;
                                        state    <= ST_HOLD;
                                    end
                                end
                            end else begin
                                cnt <= cnt - 16'd1;
                            end
                        end
                    endcase
                end

                ST_STOP_A: begin
                    if (cnt == 16'd0) begin
                        scl_oe_n <= 1'b1;
                        cnt      <= t_sta_q;
                        state    <= ST_STOP_B;
                    end else begin
                        cnt <= cnt - 16'd1;
                    end
                end

                ST_STOP_B: begin
                    if (!scl_f) begin
                        cnt <= t_sta_q;
                    end else if (cnt == 16'd0) begin
                        sda_oe_n <= 1'b1;
                        cnt      <= t_sta_q;
                        state    <= ST_STOP_WAIT;
                    end else begin
                        cnt <= cnt - 16'd1;
                    end
                end

                ST_STOP_WAIT: begin
                    // Bounded STOP observation: detects peer holding SDA low (never deadlocks)
                    if (scl_f && sda_f) begin
                        cnt   <= t_buf_q;
                        state <= ST_BUF;
                    end else if (cnt == 16'd0) begin
                        if (clearing || cleanup) begin
                            timeout_p <= 1'b1;
                        end else begin
                            arb_lost_p <= 1'b1;
                        end
                        in_txn   <= 1'b0;
                        clearing <= 1'b0;
                        cleanup  <= 1'b0;
                        scl_oe_n <= 1'b1;
                        sda_oe_n <= 1'b1;
                        state    <= ST_IDLE;
                    end else begin
                        cnt <= cnt - 16'd1;
                    end
                end

                ST_BUF: begin
                    if (cnt == 16'd0) begin
                        in_txn   <= 1'b0;
                        clearing <= 1'b0;
                        cleanup  <= 1'b0;
                        state    <= ST_IDLE;
                    end else begin
                        cnt <= cnt - 16'd1;
                    end
                end

                default: begin
                    fsm_err_p <= 1'b1;
                    state     <= ST_IDLE;
                    in_txn    <= 1'b0;
                    clearing  <= 1'b0;
                    cleanup   <= 1'b0;
                    purge_txn <= 1'b0;
                    scl_oe_n  <= 1'b1;
                    sda_oe_n  <= 1'b1;
                end
            endcase
        end
    end

    assign evt_pulse = {
        fsm_err_p,
        bad_cmd_p,
        timeout_p,
        arb_lost_p,
        nack_p,
        1'b0,
        rx_fifo_ovf,
        tx_fifo_ovf,
        xfer_done_p
    };

endmodule
