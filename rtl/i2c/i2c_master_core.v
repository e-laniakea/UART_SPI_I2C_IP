`timescale 1ns/1ps
// =============================================================================
// Module : i2c_master_core
// Purpose: Safe-FSM I2C Master supporting Standard (100 kHz), Fast (400 kHz),
//          and Fm+ (1 MHz) via programmable quarter-period prescale, command-
//          tagged TX FIFO (START/ReSTART/WRITE/READ/STOP/NACK), RX FIFO,
//          input synchronization + glitch filtering, slave clock stretching,
//          multi-master arbitration loss detection, NACK cleanup, hardware
//          watchdog timeout, and SEU FSM fault recovery.
// Requirements: REQ-I2CM-001..011
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module i2c_master_core #(
    parameter integer FIFO_DEPTH    = 16,
    parameter integer SYNC_STAGES   = 2,
    parameter integer FILTER_STAGES = 3
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire        err_cnt_clr,
    input  wire        stop_on_nack,
    input  wire [15:0] prescale,       // 50 MHz timing profile, quarter-period minus one
    input  wire [31:0] timeout_cycles, // Max SCL stretch/bus hang clocks (0 = disabled)

    // Command/Data FIFO interface
    // tx_wr_data = {3'b000, cmd_nack_on_rd[12], cmd_stop[11], cmd_write[10], cmd_read[9], cmd_start[8], data[7:0]}
    // Reserved internal token 16'h2000 requests an idle-only bus clear.
    input  wire        tx_wr_en,
    input  wire [15:0] tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Status & sticky error interface
    output wire        busy,
    output wire        bus_active,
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
    input  wire [7:0]  err_clr,        // W1C: [0]nack [1]arb_lost [2]bus_timeout [3]bad_cmd [4]tx_ovf [5]rx_ovf [6]rx_udf [7]fsm
    output reg  [7:0]  err_status,
    output reg  [15:0] nack_err_cnt,
    output reg  [15:0] timeout_err_cnt,

    // Split open-drain I2C physical pins (active-low oe_n drives 0; high releases to Z)
    input  wire        scl_i,
    output wire        scl_o,
    output reg         scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output reg         sda_oe_n
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);

    localparam [11:0] ST_IDLE        = 12'b000000000001;
    localparam [11:0] ST_START_A     = 12'b000000000010;
    localparam [11:0] ST_START_B     = 12'b000000000100;
    localparam [11:0] ST_TX_BIT      = 12'b000000001000;
    localparam [11:0] ST_TX_ACK      = 12'b000000010000;
    localparam [11:0] ST_RX_BIT      = 12'b000000100000;
    localparam [11:0] ST_RX_ACK      = 12'b000001000000;
    localparam [11:0] ST_STOP_A      = 12'b000010000000;
    localparam [11:0] ST_STOP_B      = 12'b000100000000;
    localparam [11:0] ST_HOLD        = 12'b001000000000;
    localparam [11:0] ST_STOP_FREE   = 12'b010000000000;
    localparam [11:0] ST_BUF         = 12'b100000000000;

    assign scl_o = 1'b0;
    assign sda_o = 1'b0;

    // Input synchronization & consensus glitch filtering
    wire scl_sync, sda_sync;
    wire scl_f, sda_f;

    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(1)) u_scl_sync (
        .clk(clk), .rst_n(rst_n), .din(scl_i), .dout(scl_sync)
    );
    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(1)) u_sda_sync (
        .clk(clk), .rst_n(rst_n), .din(sda_i), .dout(sda_sync)
    );
    do254_glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1)) u_scl_flt (
        .clk(clk), .rst_n(rst_n), .din(scl_sync), .dout(scl_f)
    );
    do254_glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1)) u_sda_flt (
        .clk(clk), .rst_n(rst_n), .din(sda_sync), .dout(sda_f)
    );

    reg in_txn;
    wire stop_seen, recoverable;
    wire owned_fault;
    i2c_bus_monitor u_bus_monitor (
        .clk(clk), .rst_n(rst_n), .scl(scl_f), .sda(sda_f),
        .owned_fault(owned_fault), .recover(!en && !busy && |(err_clr & 8'h84)),
        .stop_seen(stop_seen), .bus_busy(bus_active), .recoverable(recoverable)
    );

    // FIFOs
    reg         tx_pop;
    reg         rx_push;
    reg  [7:0]  rx_push_data;

    wire [15:0] tx_fifo_dout;
    wire        tx_fifo_ovf;
    wire        rx_fifo_ovf;
    wire        rx_fifo_udf;
    wire [CNT_W-1:0] tx_cnt_raw;
    wire [CNT_W-1:0] rx_cnt_raw;

    do254_sync_fifo #(
        .DATA_WIDTH (16),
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

    do254_sync_fifo #(
        .DATA_WIDTH (8),
        .DEPTH      (FIFO_DEPTH)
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
        .underflow    (rx_fifo_udf),
        .count        (rx_cnt_raw)
    );

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    // Explicit distance-two encoding. The default branch flags and recovers.
    (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
    reg [11:0] state;
    reg [1:0]  qphase;       // 0..3 within each SCL bit period
    reg [15:0] clk_cnt;
    reg [2:0]  bit_cnt;
    reg [7:0]  tx_shift;
    reg [7:0]  rx_shift;
    reg        cmd_read;
    reg        cmd_write;
    reg        cmd_stop;
    reg        cmd_nack_rd;
    reg        orig_cmd_stop;
    reg        purge_txn;
    reg [31:0] wd_cnt;

    reg        nack_p;
    reg        arb_lost_p;
    reg        timeout_p;
    reg        fsm_err_p, bad_cmd_p;
    reg        cleanup, clearing, clear_done;
    reg [3:0]  clear_count;
    reg        owned_last;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) owned_last <= 1'b0;
        else owned_last <= in_txn;
    wire expired;
    assign owned_fault = (owned_last && (timeout_p || fsm_err_p)) ||
                         (in_txn && !en) || (cleanup && expired);

    assign busy = (state != ST_IDLE) || in_txn || (en && purge_txn && !tx_empty);

    // Snapshot all zero-based terminal counts when accepting a command. The
    // phase comparator never includes divider decode or feedback arithmetic.
    reg [15:0] setup_low, sample_high, finish_high, hold_low, start_hold, bus_free;
    wire [15:0] next_setup, next_sample, next_finish, next_hold, next_start, next_free;
    i2c_timing_gen #(.FEEDBACK(SYNC_STAGES+FILTER_STAGES+1)) u_timing (
        .div(prescale), .setup_low(next_setup), .sample_high(next_sample),
        .finish_high(next_finish), .hold_low(next_hold),
        .start_hold(next_start), .bus_free(next_free)
    );
    wire clear_cmd = tx_fifo_dout == 16'h2000;
    wire invalid = (|tx_fifo_dout[15:13]) || (&tx_fifo_dout[10:9]) ||
                   !(|tx_fifo_dout[11:8]) || (tx_fifo_dout[12] && !tx_fifo_dout[9]);
    wire bit_state = (state == ST_TX_BIT) || (state == ST_RX_BIT) ||
                     (state == ST_TX_ACK) || (state == ST_RX_ACK);
    // The first controller to pull SCL down ends the shared high phase.
    // Save the last filtered high-phase data, since SDA may change as
    // soon as the bus goes low. A low before any rise is still stretching.
    reg scl_prev, sda_prev;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scl_prev <= 1;
            sda_prev <= 1;
        end else begin
            scl_prev <= scl_f;
            sda_prev <= sda_f;
        end
    end
    wire peer_fall = !clearing && scl_prev && !scl_f &&
                     (qphase == 1 || qphase == 2);
    wire sample_sda = peer_fall ? sda_prev : sda_f;
    // Only join a peer's repeated START when we already share the bus
    // and are issuing that same condition. Initial STARTs still wait.
    wire peer_restart = in_txn && scl_f && sda_prev && !sda_f;
    wire start_wait = !scl_f || !sda_f || (!in_txn && bus_active);
    wire waiting = ((state == ST_START_A) && scl_oe_n && start_wait && !peer_restart) ||
                   (bit_state && (qphase == 1) && !scl_f && !peer_fall) ||
                   ((state == ST_HOLD) && tx_empty) ||
                   ((state == ST_STOP_B) && !scl_f) ||
                   ((state == ST_STOP_FREE) && !stop_seen);
    // One-based count avoids a 32-bit decrement feeding another comparator.
    // Only explicit recovery has a fallback limit when TIMEOUT is disabled.
    wire watchdog_en = |timeout_cycles;
    wire recovering = clearing || cleanup;
    assign expired = waiting && (watchdog_en ? (wd_cnt >= timeout_cycles) :
                                 (recovering && wd_cnt >= 32'd50000));
    wire [15:0] phase_limit = qphase == 0 ? setup_low : qphase == 1 ? sample_high :
                              qphase == 2 ? finish_high : hold_low;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;
            qphase <= 0;
            clk_cnt <= 0;
            setup_low <= 0;
            sample_high <= 0;
            finish_high <= 0;
            hold_low <= 0;
            start_hold <= 0;
            bus_free <= 0;
            bit_cnt <= 0;
            tx_shift <= 0;
            rx_shift <= 0;
            cmd_read <= 0;
            cmd_write <= 0;
            cmd_stop <= 0;
            cmd_nack_rd <= 0;
            orig_cmd_stop <= 0;
            purge_txn <= 0;
            in_txn <= 0;
            wd_cnt <= 1;
            tx_pop <= 0;
            rx_push <= 0;
            rx_push_data <= 0;
            scl_oe_n <= 1;
            sda_oe_n <= 1;
            nack_p <= 0;
            arb_lost_p <= 0;
            timeout_p <= 0;
            fsm_err_p <= 0;
            bad_cmd_p <= 0;
            cleanup <= 0;
            clearing <= 0;
            clear_count <= 0;
            clear_done <= 0;
        end else begin
            tx_pop <= 0;
            rx_push <= 0;
            nack_p <= 0;
            arb_lost_p <= 0;
            timeout_p <= 0;
            fsm_err_p <= 0;
            bad_cmd_p <= 0;
            if (tx_fifo_flush) purge_txn <= 0;
            if (waiting && (watchdog_en || recovering) && !expired) wd_cnt <= wd_cnt + 1'b1;
            else wd_cnt <= 1;

            if (!en && (state != ST_IDLE)) begin
                // Immediate open-drain release, also when SCL is permanently low.
                state <= ST_IDLE;
                in_txn <= 0;
                purge_txn <= 0;
                scl_oe_n <= 1;
                sda_oe_n <= 1;
                wd_cnt <= 1;
                cleanup <= 0;
                clearing <= 0;
            end else if (expired) begin
                // Count each lost transfer once, even if its cleanup STOP stalls.
                timeout_p <= !cleanup || orig_cmd_stop;
                clk_cnt <= 0;
                if (state == ST_HOLD) begin
                    cleanup <= 1;
                    sda_oe_n <= 0;
                    state <= ST_STOP_A;
                end else begin
                    purge_txn <= !orig_cmd_stop;
                    in_txn <= 0;
                    scl_oe_n <= 1;
                    sda_oe_n <= 1;
                    state <= ST_IDLE;
                end
            end else case (state)
                ST_IDLE, ST_HOLD: begin
                    clk_cnt <= 0;
                    qphase <= 0;
                    bit_cnt <= 0;
                    if (state == ST_IDLE) begin
                        scl_oe_n <= 1;
                        sda_oe_n <= 1;
                        in_txn <= 0;
                        cleanup <= 0;
                        clearing <= 0;
                    end
                    if (!en || tx_fifo_flush || tx_empty) begin
                        purge_txn <= 0;
                    end else if (!tx_pop) begin
                        tx_pop <= 1;
                        setup_low <= next_setup;
                        sample_high <= next_sample;
                        finish_high <= next_finish;
                        hold_low <= next_hold;
                        start_hold <= next_start;
                        bus_free <= next_free;
                        tx_shift <= tx_fifo_dout[7:0];
                        cmd_read <= tx_fifo_dout[9];
                        cmd_write <= tx_fifo_dout[10];
                        cmd_stop <= tx_fifo_dout[11];
                        orig_cmd_stop <= tx_fifo_dout[11];
                        cmd_nack_rd <= tx_fifo_dout[12];
                        if (purge_txn) begin
                            if (tx_fifo_dout[11]) purge_txn <= 0;
                        end else if (clear_cmd && state == ST_IDLE) begin
                            // Never clock through a known peer transaction.
                            if (!scl_f || (bus_active && !recoverable)) begin
                                bad_cmd_p <= 1;
                            end else begin
                                clearing <= 1;
                                clear_count <= 0;
                                clear_done <= 0;
                                orig_cmd_stop <= 1;
                                in_txn <= 1;
                                scl_oe_n <= 0;
                                qphase <= 3;
                                state <= ST_TX_BIT;
                            end
                        end else if (invalid || (state == ST_IDLE && !tx_fifo_dout[8])) begin
                            bad_cmd_p <= 1;
                            if (state == ST_HOLD) begin
                                sda_oe_n <= 0;
                                orig_cmd_stop <= 1;
                                cleanup <= 1;
                                state <= ST_STOP_A;
                            end
                        end else if (tx_fifo_dout[8]) begin
                            sda_oe_n <= 1;
                            state <= ST_START_A;
                        end else if (tx_fifo_dout[10]) begin
                            sda_oe_n <= tx_fifo_dout[7];
                            state <= ST_TX_BIT;
                        end else if (tx_fifo_dout[9]) begin
                            sda_oe_n <= 1;
                            state <= ST_RX_BIT;
                        end else begin
                            sda_oe_n <= 0;
                            state <= ST_STOP_A;
                        end
                    end
                end

                ST_START_A: begin
                    // ReSTART must first finish tLOW with SDA released.
                    if (!scl_oe_n) begin
                        if (clk_cnt >= setup_low) begin
                            clk_cnt <= 0;
                            scl_oe_n <= 1;
                        end else clk_cnt <= clk_cnt + 1'b1;
                    end else if (start_wait && !peer_restart) clk_cnt <= 0;
                    else if (peer_restart || clk_cnt >= bus_free) begin
                        clk_cnt <= 0;
                        sda_oe_n <= 0;
                        in_txn <= 1;
                        state <= ST_START_B;
                    end else clk_cnt <= clk_cnt + 1'b1;
                end

                ST_START_B: begin
                    // A faster peer may end the START hold before our timer.
                    if ((scl_oe_n && !scl_f) ||
                        clk_cnt >= (scl_oe_n ? start_hold : hold_low)) begin
                        clk_cnt <= 0;
                        if (scl_oe_n) scl_oe_n <= 0;
                        else if (cmd_write) begin
                            sda_oe_n <= tx_shift[7];
                            state <= ST_TX_BIT;
                        end else if (cmd_read) begin
                            sda_oe_n <= 1;
                            state <= ST_RX_BIT;
                        end else if (cmd_stop) state <= ST_STOP_A;
                        else state <= ST_HOLD;
                    end else clk_cnt <= clk_cnt + 1'b1;
                end

                // Common bit engine for TX, RX, both ACK slots and bus clear.
                ST_TX_BIT, ST_TX_ACK, ST_RX_BIT, ST_RX_ACK: begin
                    if (waiting) clk_cnt <= 0;
                    else if (!peer_fall && clk_cnt < phase_limit) clk_cnt <= clk_cnt + 1'b1;
                    else begin
                        clk_cnt <= 0;
                        qphase <= peer_fall ? 2'd3 : qphase + 1'b1;
                        case (qphase)
                            0: scl_oe_n <= 1;
                            1: begin
                                // An early falling edge is the sample deadline.
                                // Join the low period now unless arbitration is lost.
                                if (peer_fall) scl_oe_n <= 0;
                                // The controller also transmits the ninth bit
                                // after a read. A peer ACK dominates our NACK.
                                // Retain the byte already received, release both
                                // lines and leave STOP to the winning controller.
                                if (clearing) begin
                                    clear_count <= clear_count + 1'b1;
                                    clear_done <= sda_f;
                                end else if ((state == ST_TX_BIT || state == ST_RX_ACK) &&
                                             sda_oe_n && !sample_sda) begin
                                    arb_lost_p <= 1;
                                    purge_txn <= !orig_cmd_stop;
                                    in_txn <= 0;
                                    scl_oe_n <= 1;
                                    sda_oe_n <= 1;
                                    state <= ST_IDLE;
                                end else if (state == ST_RX_BIT) begin
                                    rx_shift <= {rx_shift[6:0],sample_sda};
                                end else if (state == ST_TX_ACK && sample_sda) begin
                                    nack_p <= 1;
                                    if (stop_on_nack) begin
                                        cmd_stop <= 1;
                                        purge_txn <= !orig_cmd_stop;
                                    end
                                end
                            end
                            2: begin
                                if (clearing && !clear_done && clear_count == 9) begin
                                    timeout_p <= 1;
                                    in_txn <= 0;
                                    state <= ST_IDLE;
                                end else scl_oe_n <= 0;
                            end
                            default: begin
                                if (clearing) begin
                                    if (clear_done) begin
                                        sda_oe_n <= 0;
                                        state <= ST_STOP_A;
                                    end
                                end else if (state == ST_TX_BIT) begin
                                    if (bit_cnt == 7) begin
                                        sda_oe_n <= 1;
                                        state <= ST_TX_ACK;
                                    end else begin
                                        tx_shift <= {tx_shift[6:0],1'b0};
                                        sda_oe_n <= tx_shift[6];
                                        bit_cnt <= bit_cnt + 1'b1;
                                    end
                                end else if (state == ST_RX_BIT) begin
                                    if (bit_cnt == 7) begin
                                        rx_push <= 1;
                                        rx_push_data <= rx_shift;
                                        sda_oe_n <= cmd_nack_rd;
                                        state <= ST_RX_ACK;
                                    end else bit_cnt <= bit_cnt + 1'b1;
                                end else begin
                                    sda_oe_n <= !cmd_stop;
                                    state <= cmd_stop ? ST_STOP_A : ST_HOLD;
                                end
                            end
                        endcase
                    end
                end

                ST_STOP_A: begin
                    if (clk_cnt >= setup_low) begin
                        clk_cnt <= 0;
                        scl_oe_n <= 1;
                        state <= ST_STOP_B;
                    end else clk_cnt <= clk_cnt + 1'b1;
                end
                ST_STOP_B: begin
                    if (!scl_f) clk_cnt <= 0;
                    else if (clk_cnt >= start_hold) begin
                        sda_oe_n <= 1;
                        clk_cnt <= 0;
                        state <= ST_STOP_FREE;
                    end else clk_cnt <= clk_cnt + 1'b1;
                end
                ST_STOP_FREE: if (stop_seen) state <= ST_BUF;
                ST_BUF: begin
                    if (clk_cnt >= bus_free) begin
                        in_txn <= 0;
                        state <= ST_IDLE;
                    end else clk_cnt <= clk_cnt + 1'b1;
                end
                default: begin
                    state <= ST_IDLE;
                    clk_cnt <= 0;
                    qphase <= 0;
                    bit_cnt <= 0;
                    if (in_txn && !orig_cmd_stop) purge_txn <= 1;
                    in_txn <= 0;
                    scl_oe_n <= 1;
                    sda_oe_n <= 1;
                    fsm_err_p <= 1;
                end
            endcase
        end
    end

    // Pack 8-bit W1C status: [7]=fsm [6]=rx_udf [5]=rx_ovf [4]=tx_ovf [3]=bad_cmd [2]=bus_timeout [1]=arb_lost [0]=nack
    wire [7:0] err_events = {
        fsm_err_p,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf,
        bad_cmd_p,
        timeout_p,
        arb_lost_p,
        nack_p
    };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            err_status      <= 8'd0;
            nack_err_cnt    <= 16'd0;
            timeout_err_cnt <= 16'd0;
        end else begin
            err_status <= (err_status & ~err_clr) | err_events;
            if (err_cnt_clr) begin
                nack_err_cnt    <= 16'd0;
                timeout_err_cnt <= 16'd0;
            end else begin
                if (nack_p && (nack_err_cnt != 16'hFFFF))
                    nack_err_cnt <= nack_err_cnt + 16'd1;
                if (timeout_p && (timeout_err_cnt != 16'hFFFF))
                    timeout_err_cnt <= timeout_err_cnt + 16'd1;
            end
        end
    end

endmodule

// 50 MHz profiles. Counts are cycles minus one. Keep arithmetic 16-bit by
// budgeting each half of tHIGH separately. Account only for known pipeline
// latency. Any extra wait (line rise time or stretching) extends the period.
module i2c_timing_gen #(parameter integer FEEDBACK = 6) (
    input wire [15:0] div,
    output wire [15:0] setup_low, sample_high, finish_high, hold_low,
    output wire [15:0] start_hold, bus_free
);
    wire standard = div >= 124;
    wire fast = div >= 30;
    wire [15:0] q = div < 12 ? 16'd12 : div;
    assign hold_low = q;
    assign setup_low = q == 12 ? 16'd11 : fast && q < 33 ? 16'd63 - q : q;
    assign start_hold = standard && q < 199 ? 16'd199 : q;
    assign bus_free = standard && q < 234 ? 16'd234 : fast && q < 64 ? 16'd64 :
                      q < 24 ? 16'd24 : q;
    // 25+25 cycles at div=12, 65+60 at div=30, 250+250 at div=124.
    wire [15:0] half_high = (q == 30 || q == 31) ? 16'd29 : q;
    localparam [15:0] FRONT = (FEEDBACK+1)/2;
    localparam [15:0] BACK = FEEDBACK/2;
    assign sample_high = half_high > FRONT ? half_high - FRONT - (q == 12 ? 16'd1 : 16'd0) : 16'd1;
    assign finish_high = half_high > BACK ? half_high - BACK : 16'd1;
endmodule

module i2c_bus_monitor (
    input wire clk, rst_n, scl, sda, owned_fault, recover,
    output wire stop_seen,
    output reg bus_busy, recoverable
);
    reg sda_d;
    assign stop_seen = scl && !sda_d && sda;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sda_d <= 1;
            bus_busy <= 0;
            recoverable <= 0;
        end else begin
            sda_d <= sda;
            if (owned_fault) recoverable <= 1;
            if (scl && sda_d && !sda) begin
                recoverable <= 0;
                bus_busy <= 1;
            end else if (stop_seen || (recoverable && recover && scl && sda)) begin
                bus_busy <= 0;
                recoverable <= 0;
            end
        end
    end
endmodule
