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
    input  wire [15:0] prescale,       // Quarter-SCL period in clk cycles (clamped >= 8)
    input  wire [31:0] timeout_cycles, // Max SCL stretch/bus hang clocks (0 = disabled)

    // Command/Data FIFO interface
    // tx_wr_data = {3'b000, cmd_nack_on_rd[12], cmd_stop[11], cmd_write[10], cmd_read[9], cmd_start[8], data[7:0]}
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
    input  wire [7:0]  err_clr,        // W1C: [0]nack [1]arb_lost [2]bus_timeout [4]tx_ovf [5]rx_ovf [6]rx_udf [7]fsm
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

    localparam [3:0] ST_IDLE    = 4'd0;
    localparam [3:0] ST_START_A = 4'd1;
    localparam [3:0] ST_START_B = 4'd2;
    localparam [3:0] ST_TX_BIT  = 4'd3;
    localparam [3:0] ST_TX_ACK  = 4'd4;
    localparam [3:0] ST_RX_BIT  = 4'd5;
    localparam [3:0] ST_RX_ACK  = 4'd6;
    localparam [3:0] ST_STOP_A  = 4'd7;
    localparam [3:0] ST_STOP_B  = 4'd8;
    localparam [3:0] ST_HOLD    = 4'd9;
    localparam [3:0] ST_STOP_FREE = 4'd10;
    localparam [3:0] ST_BUF = 4'd11;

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

    reg sda_f_d;
    reg scl_f_d;
    reg bus_busy_r;
    reg in_txn; // Master owns bus after START until STOP/arb_loss/timeout
    wire stop_seen = scl_f && !sda_f_d && sda_f;
    reg recoverable, owned_last;
    wire owned_fault;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scl_f_d    <= 1'b1;
            sda_f_d    <= 1'b1;
            bus_busy_r <= 1'b0;
            recoverable <= 1'b0;
            owned_last <= 1'b0;
        end else begin
            scl_f_d <= scl_f;
            sda_f_d <= sda_f;
            owned_last <= in_txn;
            if (owned_fault) recoverable <= 1'b1;
            if (scl_f && sda_f_d && !sda_f) begin
                recoverable <= 1'b0;
                bus_busy_r <= 1'b1; // External or local START observed
            end else if (stop_seen) begin
                recoverable <= 1'b0;
                bus_busy_r <= 1'b0; // External or local STOP observed
            end
            // Explicit software recovery only: a high data bit alone is NOT idle.
            else if (recoverable && !en && !busy && scl_f && sda_f && (| (err_clr & 8'h84))) begin
                bus_busy_r <= 1'b0;
                recoverable <= 1'b0;
            end
        end
    end

    assign bus_active = bus_busy_r;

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

    (* fsm_safe_state = "default_state" *)
    reg [3:0]  state;
    reg [1:0]  qphase;       // 0..3 within each SCL bit period
    reg [15:0] clk_cnt;
    reg [15:0] q_period;
    reg [2:0]  bit_cnt;
    reg [7:0]  tx_shift;
    reg [7:0]  rx_shift;
    reg        cmd_start;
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
    reg        fsm_err_p;
    assign owned_fault = owned_last && (timeout_p || fsm_err_p);

    assign busy = (state != ST_IDLE) || in_txn || (en && purge_txn && !tx_empty);

    wire [15:0] clamped_prescale = (prescale < 16'd8) ? 16'd8 : prescale;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            qphase       <= 2'd0;
            clk_cnt      <= 16'd0;
            q_period     <= 16'd16;
            bit_cnt      <= 3'd0;
            tx_shift     <= 8'd0;
            rx_shift     <= 8'd0;
            cmd_start    <= 1'b0;
            cmd_read     <= 1'b0;
            cmd_write    <= 1'b0;
            cmd_stop      <= 1'b0;
            cmd_nack_rd   <= 1'b0;
            orig_cmd_stop <= 1'b0;
            purge_txn     <= 1'b0;
            in_txn        <= 1'b0;
            wd_cnt        <= 32'd0;
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            rx_push_data  <= 8'd0;
            scl_oe_n      <= 1'b1;
            sda_oe_n      <= 1'b1;
            nack_p        <= 1'b0;
            arb_lost_p    <= 1'b0;
            timeout_p     <= 1'b0;
            fsm_err_p     <= 1'b0;
        end else begin
            tx_pop     <= 1'b0;
            rx_push    <= 1'b0;
            nack_p     <= 1'b0;
            arb_lost_p <= 1'b0;
            timeout_p  <= 1'b0;
            fsm_err_p  <= 1'b0;
            if (!en || tx_fifo_flush)
                purge_txn <= 1'b0;

            case (state)
                ST_IDLE: begin
                    scl_oe_n <= 1'b1;
                    sda_oe_n <= 1'b1;
                    clk_cnt  <= 16'd0;
                    qphase   <= 2'd0;
                    bit_cnt  <= 3'd0;
                    wd_cnt   <= 32'd0;
                    in_txn   <= 1'b0;

                    if (!en || tx_fifo_flush) begin
                        purge_txn <= 1'b0;
                    end else if (!tx_pop) begin
                        if (tx_empty) begin
                            purge_txn <= 1'b0;
                        end else if (purge_txn) begin
                            tx_pop <= 1'b1;
                            if (tx_fifo_dout[11])
                                purge_txn <= 1'b0;
                        end else if (!tx_fifo_dout[8]) begin
                            // Require CMD_START to begin any bus transaction from IDLE
                            tx_pop <= 1'b1;
                        end else begin
                            q_period      <= clamped_prescale;
                            tx_shift      <= tx_fifo_dout[7:0];
                            cmd_start     <= tx_fifo_dout[8];
                            cmd_read      <= tx_fifo_dout[9];
                            cmd_write     <= tx_fifo_dout[10];
                            cmd_stop      <= tx_fifo_dout[11];
                            orig_cmd_stop <= tx_fifo_dout[11];
                            cmd_nack_rd   <= tx_fifo_dout[12];
                            tx_pop        <= 1'b1;
                            state         <= ST_START_A;
                        end
                    end
                end

                ST_START_A: begin
                    // Prepare SCL=Z, SDA=Z (for ReSTART, allow bus high setup; for initial START wait free bus)
                    scl_oe_n <= 1'b1;
                    sda_oe_n <= 1'b1;
                    if (!scl_f || !sda_f || (!in_txn && bus_busy_r)) begin
                        // Wait for SCL high (clock stretching or external bus busy) with watchdog
                        clk_cnt <= 16'd0;
                        if (timeout_cycles != 32'd0) begin
                            if (wd_cnt >= timeout_cycles) begin
                                timeout_p <= 1'b1;
                                purge_txn <= !orig_cmd_stop;
                                in_txn    <= 1'b0;
                                state     <= ST_IDLE;
                            end else begin
                                wd_cnt <= wd_cnt + 32'd1;
                            end
                        end
                    end else begin
                        wd_cnt <= 32'd0;
                        if (clk_cnt >= q_period) begin
                            clk_cnt  <= 16'd0;
                            qphase   <= 2'd0;
                            sda_oe_n <= 1'b0; // Pull SDA low while SCL is high => START
                            in_txn   <= 1'b1;
                            state    <= ST_START_B;
                        end else begin
                            clk_cnt <= clk_cnt + 16'd1;
                        end
                    end
                end

                ST_START_B: begin
                    // Hold START setup (tHD;STA), then drop SCL low for tHD;DAT before releasing SDA
                    if (qphase == 2'd0) begin
                        scl_oe_n <= 1'b1;
                        sda_oe_n <= 1'b0;
                        if (!in_txn && !scl_f) begin
                            state <= ST_START_A;
                        end else if (clk_cnt >= q_period) begin
                            clk_cnt  <= 16'd0;
                            scl_oe_n <= 1'b0;
                            qphase   <= 2'd1;
                        end else begin
                            clk_cnt <= clk_cnt + 16'd1;
                        end
                    end else begin
                        scl_oe_n <= 1'b0;
                        sda_oe_n <= 1'b0;
                        if (clk_cnt >= q_period) begin
                            clk_cnt <= 16'd0;
                            qphase  <= 2'd0;
                            bit_cnt <= 3'd0;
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
                                state    <= ST_HOLD;
                            end
                        end else begin
                            clk_cnt <= clk_cnt + 16'd1;
                        end
                    end
                end

                ST_TX_BIT: begin
                    case (qphase)
                        2'd0: begin
                            scl_oe_n <= 1'b0;
                            sda_oe_n <= tx_shift[7];
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd1;
                                scl_oe_n <= 1'b1; // Release SCL high
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        2'd1: begin
                            // Wait for SCL to actually rise (clock stretch check)
                            scl_oe_n <= 1'b1;
                            if (!scl_f) begin
                                if (timeout_cycles != 32'd0) begin
                                    if (wd_cnt >= timeout_cycles) begin
                                        timeout_p <= 1'b1;
                                        purge_txn <= !orig_cmd_stop;
                                        in_txn    <= 1'b0;
                                        scl_oe_n  <= 1'b1;
                                        sda_oe_n  <= 1'b1;
                                        state     <= ST_IDLE;
                                    end else begin
                                        wd_cnt <= wd_cnt + 32'd1;
                                    end
                                end
                            end else begin
                                wd_cnt <= 32'd0;
                                if (clk_cnt >= q_period) begin
                                    clk_cnt <= 16'd0;
                                    qphase  <= 2'd2;
                                    // Arbitration check at middle of SCL high
                                    if (sda_oe_n && !sda_f) begin
                                        arb_lost_p <= 1'b1;
                                        purge_txn  <= !orig_cmd_stop;
                                        in_txn     <= 1'b0;
                                        scl_oe_n   <= 1'b1;
                                        sda_oe_n   <= 1'b1;
                                        state      <= ST_IDLE;
                                    end
                                end else begin
                                    clk_cnt <= clk_cnt + 16'd1;
                                end
                            end
                        end
                        2'd2: begin
                            scl_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd3;
                                scl_oe_n <= 1'b0; // Pull SCL low
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        default: begin // 2'd3 hold before next bit or ACK
                            scl_oe_n <= 1'b0;
                            if (clk_cnt >= q_period) begin
                                clk_cnt <= 16'd0;
                                qphase  <= 2'd0;
                                if (bit_cnt == 3'd7) begin
                                    sda_oe_n <= 1'b1; // Release SDA for slave ACK
                                    state    <= ST_TX_ACK;
                                end else begin
                                    tx_shift <= {tx_shift[6:0], 1'b0};
                                    sda_oe_n <= tx_shift[6];
                                    bit_cnt  <= bit_cnt + 3'd1;
                                end
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                    endcase
                end

                ST_TX_ACK: begin
                    case (qphase)
                        2'd0: begin
                            scl_oe_n <= 1'b0;
                            sda_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd1;
                                scl_oe_n <= 1'b1;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        2'd1: begin
                            scl_oe_n <= 1'b1;
                            if (!scl_f) begin
                                if (timeout_cycles != 32'd0) begin
                                    if (wd_cnt >= timeout_cycles) begin
                                        timeout_p <= 1'b1;
                                        purge_txn <= !orig_cmd_stop;
                                        in_txn    <= 1'b0;
                                        scl_oe_n  <= 1'b1;
                                        sda_oe_n  <= 1'b1;
                                        state     <= ST_IDLE;
                                    end else begin
                                        wd_cnt <= wd_cnt + 32'd1;
                                    end
                                end
                            end else begin
                                wd_cnt <= 32'd0;
                                if (clk_cnt >= q_period) begin
                                    clk_cnt <= 16'd0;
                                    qphase  <= 2'd2;
                                    if (sda_f) begin
                                        nack_p <= 1'b1;
                                        if (stop_on_nack) begin
                                            cmd_stop  <= 1'b1;
                                            purge_txn <= !orig_cmd_stop;
                                        end
                                    end
                                end else begin
                                    clk_cnt <= clk_cnt + 16'd1;
                                end
                            end
                        end
                        2'd2: begin
                            scl_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd3;
                                scl_oe_n <= 1'b0;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        default: begin // 2'd3
                            scl_oe_n <= 1'b0;
                            if (clk_cnt >= q_period) begin
                                clk_cnt <= 16'd0;
                                qphase  <= 2'd0;
                                if (cmd_stop) begin
                                    sda_oe_n <= 1'b0;
                                    state    <= ST_STOP_A;
                                end else begin
                                    state    <= ST_HOLD;
                                end
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                    endcase
                end

                ST_RX_BIT: begin
                    case (qphase)
                        2'd0: begin
                            scl_oe_n <= 1'b0;
                            sda_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd1;
                                scl_oe_n <= 1'b1;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        2'd1: begin
                            scl_oe_n <= 1'b1;
                            if (!scl_f) begin
                                if (timeout_cycles != 32'd0) begin
                                    if (wd_cnt >= timeout_cycles) begin
                                        timeout_p <= 1'b1;
                                        purge_txn <= !orig_cmd_stop;
                                        in_txn    <= 1'b0;
                                        scl_oe_n  <= 1'b1;
                                        sda_oe_n  <= 1'b1;
                                        state     <= ST_IDLE;
                                    end else begin
                                        wd_cnt <= wd_cnt + 32'd1;
                                    end
                                end
                            end else begin
                                wd_cnt <= 32'd0;
                                if (clk_cnt >= q_period) begin
                                    clk_cnt  <= 16'd0;
                                    qphase   <= 2'd2;
                                    rx_shift <= {rx_shift[6:0], sda_f};
                                end else begin
                                    clk_cnt <= clk_cnt + 16'd1;
                                end
                            end
                        end
                        2'd2: begin
                            scl_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd3;
                                scl_oe_n <= 1'b0;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        default: begin
                            scl_oe_n <= 1'b0;
                            if (clk_cnt >= q_period) begin
                                clk_cnt <= 16'd0;
                                qphase  <= 2'd0;
                                if (bit_cnt == 3'd7) begin
                                    rx_push      <= 1'b1;
                                    rx_push_data <= rx_shift;
                                    sda_oe_n     <= cmd_nack_rd; // 0=ACK, 1=NACK
                                    state        <= ST_RX_ACK;
                                end else begin
                                    bit_cnt <= bit_cnt + 3'd1;
                                end
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                    endcase
                end

                ST_RX_ACK: begin
                    case (qphase)
                        2'd0: begin
                            scl_oe_n <= 1'b0;
                            sda_oe_n <= cmd_nack_rd;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd1;
                                scl_oe_n <= 1'b1;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        2'd1: begin
                            scl_oe_n <= 1'b1;
                            if (!scl_f) begin
                                if (timeout_cycles != 32'd0) begin
                                    if (wd_cnt >= timeout_cycles) begin
                                        timeout_p <= 1'b1;
                                        purge_txn <= !orig_cmd_stop;
                                        in_txn    <= 1'b0;
                                        scl_oe_n  <= 1'b1;
                                        sda_oe_n  <= 1'b1;
                                        state     <= ST_IDLE;
                                    end else begin
                                        wd_cnt <= wd_cnt + 32'd1;
                                    end
                                end
                            end else begin
                                wd_cnt <= 32'd0;
                                if (clk_cnt >= q_period) begin
                                    clk_cnt <= 16'd0;
                                    qphase  <= 2'd2;
                                end else begin
                                    clk_cnt <= clk_cnt + 16'd1;
                                end
                            end
                        end
                        2'd2: begin
                            scl_oe_n <= 1'b1;
                            if (clk_cnt >= q_period) begin
                                clk_cnt  <= 16'd0;
                                qphase   <= 2'd3;
                                scl_oe_n <= 1'b0;
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                        default: begin
                            scl_oe_n <= 1'b0;
                            if (clk_cnt >= q_period) begin
                                clk_cnt <= 16'd0;
                                qphase  <= 2'd0;
                                if (cmd_stop) begin
                                    sda_oe_n <= 1'b0;
                                    state    <= ST_STOP_A;
                                end else begin
                                    sda_oe_n <= 1'b1;
                                    state    <= ST_HOLD;
                                end
                            end else begin
                                clk_cnt <= clk_cnt + 16'd1;
                            end
                        end
                    endcase
                end

                ST_STOP_A: begin
                    // Drive SDA low while SCL low, then release SCL high
                    scl_oe_n <= 1'b0;
                    sda_oe_n <= 1'b0;
                    if (clk_cnt >= q_period) begin
                        clk_cnt  <= 16'd0;
                        scl_oe_n <= 1'b1;
                        state    <= ST_STOP_B;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_STOP_B: begin
                    scl_oe_n <= 1'b1;
                    if (!scl_f) begin
                        clk_cnt <= 16'd0;
                        if (timeout_cycles != 32'd0) begin
                            if (wd_cnt >= timeout_cycles) begin
                                timeout_p <= 1'b1;
                                purge_txn <= !orig_cmd_stop;
                                in_txn    <= 1'b0;
                                sda_oe_n  <= 1'b1;
                                state     <= ST_IDLE;
                            end else begin
                                wd_cnt <= wd_cnt + 32'd1;
                            end
                        end
                    end else if (clk_cnt >= q_period) begin
                        sda_oe_n <= 1'b1; // Release SDA while SCL is high => STOP
                        wd_cnt   <= 32'd0;
                        clk_cnt  <= 16'd0;
                        state    <= ST_STOP_FREE;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_STOP_FREE: begin
                    if (stop_seen) begin
                        clk_cnt <= 16'd0;
                        state <= ST_BUF;
                    end else if (timeout_cycles != 0) begin
                        if (wd_cnt >= timeout_cycles) begin
                            timeout_p <= 1'b1;
                            purge_txn <= !orig_cmd_stop;
                            in_txn <= 1'b0;
                            state <= ST_IDLE;
                        end else wd_cnt <= wd_cnt + 1'b1;
                    end
                end

                ST_BUF: begin
                    if (clk_cnt >= q_period) begin
                        clk_cnt <= 16'd0;
                        in_txn  <= 1'b0;
                        state   <= ST_IDLE;
                    end else begin
                        clk_cnt <= clk_cnt + 16'd1;
                    end
                end

                ST_HOLD: begin
                    // Hold SCL low between bytes/commands until next TX command arrives
                    scl_oe_n <= 1'b0;
                    if (!en) begin
                        sda_oe_n <= 1'b0;
                        clk_cnt  <= 16'd0;
                        state    <= ST_STOP_A;
                    end else if (!tx_empty && !tx_pop) begin
                        wd_cnt        <= 32'd0;
                        clk_cnt       <= 16'd0;
                        qphase        <= 2'd0;
                        bit_cnt       <= 3'd0;
                        q_period      <= clamped_prescale;
                        tx_shift      <= tx_fifo_dout[7:0];
                        cmd_start     <= tx_fifo_dout[8];
                        cmd_read      <= tx_fifo_dout[9];
                        cmd_write     <= tx_fifo_dout[10];
                        cmd_stop      <= tx_fifo_dout[11];
                        orig_cmd_stop <= tx_fifo_dout[11];
                        cmd_nack_rd   <= tx_fifo_dout[12];
                        tx_pop        <= 1'b1;

                        if (tx_fifo_dout[8]) begin
                            // ReSTART: release SDA high while SCL low, then raise SCL high in ST_START_A
                            sda_oe_n <= 1'b1;
                            state    <= ST_START_A;
                        end else if (tx_fifo_dout[10]) begin
                            sda_oe_n <= tx_fifo_dout[7];
                            state    <= ST_TX_BIT;
                        end else if (tx_fifo_dout[9]) begin
                            sda_oe_n <= 1'b1;
                            state    <= ST_RX_BIT;
                        end else if (tx_fifo_dout[11]) begin
                            sda_oe_n <= 1'b0;
                            state    <= ST_STOP_A;
                        end
                    end else if (timeout_cycles != 32'd0) begin
                        if (wd_cnt >= timeout_cycles) begin
                            timeout_p <= 1'b1;
                            sda_oe_n  <= 1'b0;
                            clk_cnt   <= 16'd0;
                            state     <= ST_STOP_A;
                        end else begin
                            wd_cnt <= wd_cnt + 32'd1;
                        end
                    end
                end

                default: begin
                    state     <= ST_IDLE;
                    clk_cnt   <= 16'd0;
                    qphase    <= 2'd0;
                    bit_cnt   <= 3'd0;
                    if (in_txn && !orig_cmd_stop)
                        purge_txn <= 1'b1;
                    in_txn    <= 1'b0;
                    scl_oe_n  <= 1'b1;
                    sda_oe_n  <= 1'b1;
                    fsm_err_p <= 1'b1;
                end
            endcase
        end
    end

    // Pack 8-bit W1C status: [7]=fsm [6]=rx_udf [5]=rx_ovf [4]=tx_ovf [3]=unused [2]=bus_timeout [1]=arb_lost [0]=nack
    wire [7:0] err_events = {
        fsm_err_p,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf,
        1'b0,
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
