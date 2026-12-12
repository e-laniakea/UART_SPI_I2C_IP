`timescale 1ns/1ps
// =============================================================================
// Module : spi_master_core
// Purpose: Safe-FSM full-duplex SPI Master supporting all 4 (CPOL, CPHA)
//          modes, programmable clock divider, MSB/LSB-first, multi-CS (1..8),
//          cs_hold burst framing, internal BIT loopback, TX/RX FWFT FIFOs,
//          error counters, and SEU fault recovery.
// Requirements: REQ-SPIM-001..009
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_master_core_ext #(
    parameter integer DATA_WIDTH  = 8,
    parameter integer FIFO_DEPTH  = 16,
    parameter integer NUM_CS      = 4,
    parameter integer SYNC_STAGES = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // Control & configuration
    input  wire                  en,
    input  wire                  tx_fifo_flush,
    input  wire                  rx_fifo_flush,
    input  wire                  loopback_en,
    input  wire                  err_cnt_clr,
    input  wire [15:0]           sclk_div,      // External divider floor = SYNC_STAGES, BIT has no floor
    input  wire                  cpol,
    input  wire                  cpha,
    input  wire                  lsb_first,
    input  wire                  cs_hold,
    input  wire [2:0]            cs_sel,

    // FIFO Data Interface
    input  wire                  tx_wr_en,
    input  wire [DATA_WIDTH-1:0] tx_wr_data,
    input  wire                  rx_rd_en,
    output wire [DATA_WIDTH-1:0] rx_rd_data,

    // Status & sticky error interface
    output wire                  busy,
    output wire                  tx_full,
    output wire                  tx_empty,
    output wire                  tx_almost_full,
    output wire                  tx_almost_empty,
    output wire                  rx_full,
    output wire                  rx_empty,
    output wire                  rx_almost_full,
    output wire                  rx_almost_empty,
    output wire [15:0]           tx_count,
    output wire [15:0]           rx_count,
    input  wire [7:0]            err_clr,       // W1C: [0]tx_ovf [1]rx_ovf [2]rx_udf [5]timeout [6]bad_cs [7]fsm_err
    output reg  [7:0]            err_status,
    output reg  [15:0]           rx_ovf_cnt,

    // Physical SPI Master Pins
    output reg                   spi_sclk,
    output reg                   spi_mosi,
    input  wire                  spi_miso,
    output reg  [NUM_CS-1:0]     spi_cs_n,
    input  wire [31:0]           timeout_cycles // continuous CS-low budget, zero disables
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);
    localparam integer BIT_W = $clog2(DATA_WIDTH + 1);

    localparam [4:0] ST_IDLE        = 5'b00001;
    localparam [4:0] ST_CS_SETUP    = 5'b00010;
    localparam [4:0] ST_SHIFT       = 5'b00100;
    localparam [4:0] ST_CS_HOLD     = 5'b01000;
    localparam [4:0] ST_CS_EXIT     = 5'b10000;

    // synthesis translate_off
    initial begin
        if (!(DATA_WIDTH == 8 || DATA_WIDTH == 16 || DATA_WIDTH == 32))
            $fatal(1, "spi_master_core: DATA_WIDTH (%0d) must be 8, 16, or 32", DATA_WIDTH);
        if (NUM_CS < 1 || NUM_CS > 8)
            $fatal(1, "spi_master_core: NUM_CS (%0d) must be 1..8", NUM_CS);
    end
    // synthesis translate_on

    // Explicit distance-two encoding. The default branch flags and recovers.
    (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
    reg [4:0] state;
    reg [15:0]           div_cnt;
    reg [15:0]           eff_div;
    reg [15:0]           setup_div;
    reg [BIT_W-1:0]      bit_cnt;
    reg [DATA_WIDTH-1:0] tx_shreg;
    reg [DATA_WIDTH-1:0] rx_shreg;
    reg                  phase;        // 0 = first half of SCLK cycle, 1 = second half
    reg                  cfg_cpol;
    reg                  cfg_cpha;
    reg                  cfg_lsb;
    reg                  cfg_hold;
    reg                  cfg_loopback;
    reg                  fsm_err_pulse;

    reg                  tx_pop;
    reg                  rx_push;
    reg [DATA_WIDTH-1:0] rx_push_data;

    wire [DATA_WIDTH-1:0] tx_fifo_dout;
    wire                  tx_fifo_ovf;
    wire                  rx_fifo_ovf;
    wire                  rx_fifo_udf;
    wire [CNT_W-1:0]      tx_cnt_raw;
    wire [CNT_W-1:0]      rx_cnt_raw;

    wire                  miso_sync;
    wire                  miso_eff = cfg_loopback ? spi_mosi : miso_sync;

    do254_sync_ff #(
        .WIDTH     (1),
        .STAGES    (SYNC_STAGES),
        .RESET_VAL (0)
    ) u_miso_sync (
        .clk   (clk),
        .rst_n (rst_n),
        .din   (spi_miso),
        .dout  (miso_sync)
    );

    do254_sync_fifo #(
        .DATA_WIDTH (DATA_WIDTH),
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
        .DATA_WIDTH (DATA_WIDTH),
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

    assign busy     = (state != ST_IDLE);
    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    // Out-of-range selections leave every pin high and preserve the FIFO head.
    wire [7:0] cs_mask = 8'b1 << cs_sel;
    wire [NUM_CS-1:0] selected_n = ~cs_mask[NUM_CS-1:0];
    wire tx_pending = en && !tx_empty && !tx_fifo_flush;
    wire bad_cs = (state == ST_IDLE) && tx_pending && (&selected_n);
    wire continue_burst = tx_pending && cfg_hold && cs_hold && (spi_cs_n == selected_n);

    // A pin value launched at a shift edge needs at least SYNC_STAGES + 1
    // clocks to reach the sampler. Add board and slave delays in software.
    wire [15:0] requested_div = (!loopback_en && sclk_div < SYNC_STAGES[15:0]) ?
                               SYNC_STAGES[15:0] : sclk_div;

    // Time the whole assertion, including inter-word gaps. A normal release
    // on the last permitted clock completes without a timeout.
    reg [31:0] cs_cycles;
    wire cs_active = (state == ST_CS_SETUP) || (state == ST_SHIFT) || (state == ST_CS_HOLD);
    wire cs_done = (state == ST_CS_HOLD) && (div_cnt >= eff_div) && !continue_burst;
    wire [31:0] cs_next = cs_cycles + 32'd1;
    wire timeout_hit = cs_active && !cs_done && (timeout_cycles != 0) &&
                       (cs_next >= timeout_cycles);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            cs_cycles <= 32'd0;
        else if (!cs_active || (timeout_cycles == 0))
            cs_cycles <= 32'd0;
        else
            cs_cycles <= cs_next;
    end

    wire [DATA_WIDTH-1:0] rx_shifted_next = cfg_lsb ?
        {miso_eff, rx_shreg[DATA_WIDTH-1:1]} :
        {rx_shreg[DATA_WIDTH-2:0], miso_eff};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            div_cnt       <= 16'd0;
            eff_div       <= 16'd3;
            setup_div     <= 16'd5;
            bit_cnt       <= {BIT_W{1'b0}};
            tx_shreg      <= {DATA_WIDTH{1'b0}};
            rx_shreg      <= {DATA_WIDTH{1'b0}};
            phase         <= 1'b0;
            cfg_cpol      <= 1'b0;
            cfg_cpha      <= 1'b0;
            cfg_lsb       <= 1'b0;
            cfg_hold      <= 1'b0;
            cfg_loopback  <= 1'b0;
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            rx_push_data  <= {DATA_WIDTH{1'b0}};
            spi_sclk      <= 1'b0;
            spi_mosi      <= 1'b0;
            spi_cs_n      <= {NUM_CS{1'b1}};
            fsm_err_pulse <= 1'b0;
        end else begin
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            fsm_err_pulse <= 1'b0;

            if (timeout_hit) begin
                spi_cs_n <= {NUM_CS{1'b1}};
                spi_sclk <= cfg_cpol;
                spi_mosi <= 1'b0;
                div_cnt  <= 16'd0;
                state    <= ST_CS_EXIT;
            end else case (state)
                ST_IDLE: begin
                    spi_sclk <= cpol;
                    spi_cs_n <= {NUM_CS{1'b1}};
                    div_cnt  <= 16'd0;
                    phase    <= 1'b0;
                    // If CPOL changed during a previous frame, let the
                    // registered SCLK settle with all CS high for one clk.
                    // Keep the FIFO head until the actual CS assertion.
                    if (tx_pending && !bad_cs && (spi_sclk == cpol)) begin
                        cfg_cpol   <= cpol;
                        cfg_cpha   <= cpha;
                        cfg_lsb    <= lsb_first;
                        cfg_hold     <= cs_hold;
                        cfg_loopback <= loopback_en;
                        eff_div    <= requested_div;
                        setup_div  <= (requested_div < 16'd5) ? 16'd5 : requested_div;
                        tx_shreg   <= tx_fifo_dout;
                        rx_shreg   <= {DATA_WIDTH{1'b0}};
                        bit_cnt    <= {BIT_W{1'b0}};
                        tx_pop     <= 1'b1;
                        spi_cs_n   <= selected_n;
                        spi_mosi   <= (!cpha) ? (lsb_first ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1]) : 1'b0;
                        state      <= ST_CS_SETUP;
                    end
                end

                ST_CS_SETUP: begin
                    if (div_cnt >= setup_div) begin
                        div_cnt <= 16'd0;
                        phase   <= 1'b0;
                        if (cfg_cpha) begin
                            // CPHA=1: leading edge shifts out data and toggles SCLK
                            spi_sclk <= ~cfg_cpol;
                            spi_mosi <= cfg_lsb ? tx_shreg[0] : tx_shreg[DATA_WIDTH-1];
                        end
                        state <= ST_SHIFT;
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                ST_SHIFT: begin
                    if (div_cnt >= eff_div) begin
                        div_cnt <= 16'd0;
                        if (!phase) begin
                            // Mid-cycle boundary (end of first half)
                            phase <= 1'b1;
                            if (!cfg_cpha) begin
                                // CPHA=0: sample MISO on leading edge, drive SCLK active
                                spi_sclk <= ~cfg_cpol;
                                rx_shreg <= rx_shifted_next;
                            end else begin
                                // CPHA=1: sample MISO on trailing edge, return SCLK idle
                                spi_sclk <= cfg_cpol;
                                rx_shreg <= rx_shifted_next;
                            end
                        end else begin
                            // Full bit period boundary (end of second half)
                            phase <= 1'b0;
                            if (bit_cnt == (DATA_WIDTH[BIT_W-1:0] - 1'b1)) begin
                                if (!cfg_cpha)
                                    spi_sclk <= cfg_cpol;
                                rx_push      <= 1'b1;
                                rx_push_data <= rx_shreg;
                                state        <= ST_CS_HOLD;
                            end else begin
                                bit_cnt  <= bit_cnt + 1'b1;
                                if (cfg_lsb) begin
                                    tx_shreg <= {1'b0, tx_shreg[DATA_WIDTH-1:1]};
                                    spi_mosi <= tx_shreg[1];
                                end else begin
                                    tx_shreg <= {tx_shreg[DATA_WIDTH-2:0], 1'b0};
                                    spi_mosi <= tx_shreg[DATA_WIDTH-2];
                                end

                                if (!cfg_cpha)
                                    spi_sclk <= cfg_cpol;
                                else
                                    spi_sclk <= ~cfg_cpol;
                            end
                        end
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                ST_CS_HOLD: begin
                    spi_sclk <= cfg_cpol;
                    if (continue_burst) begin
                        if (div_cnt >= eff_div) begin
                            div_cnt   <= 16'd0;
                            setup_div <= eff_div;
                            tx_shreg  <= tx_fifo_dout;
                            rx_shreg <= {DATA_WIDTH{1'b0}};
                            bit_cnt  <= {BIT_W{1'b0}};
                            phase    <= 1'b0;
                            tx_pop   <= 1'b1;
                            spi_mosi <= (!cfg_cpha) ? (cfg_lsb ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1]) : spi_mosi;
                            state    <= ST_CS_SETUP;
                        end else begin
                            div_cnt <= div_cnt + 16'd1;
                        end
                    end else if (div_cnt >= eff_div) begin
                        div_cnt  <= 16'd0;
                        spi_cs_n <= {NUM_CS{1'b1}};
                        state    <= ST_CS_EXIT;
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                ST_CS_EXIT: begin
                    spi_cs_n <= {NUM_CS{1'b1}};
                    spi_sclk <= cfg_cpol;
                    if (div_cnt >= eff_div) begin
                        div_cnt <= 16'd0;
                        state   <= ST_IDLE;
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                default: begin
                    state         <= ST_IDLE;
                    div_cnt       <= 16'd0;
                    bit_cnt       <= {BIT_W{1'b0}};
                    phase         <= 1'b0;
                    spi_sclk      <= cpol;
                    spi_mosi      <= 1'b0;
                    spi_cs_n      <= {NUM_CS{1'b1}};
                    fsm_err_pulse <= 1'b1;
                end
            endcase
        end
    end

    wire [7:0] err_events = {
        fsm_err_pulse,
        bad_cs,
        timeout_hit,
        2'b00,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf
    };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            err_status <= 8'd0;
            rx_ovf_cnt <= 16'd0;
        end else begin
            err_status <= (err_status & ~err_clr) | err_events;
            if (err_cnt_clr)
                rx_ovf_cnt <= 16'd0;
            else if (rx_fifo_ovf && (rx_ovf_cnt != 16'hFFFF))
                rx_ovf_cnt <= rx_ovf_cnt + 16'd1;
        end
    end

endmodule

// Direct-instantiation interface retained for legacy users without a watchdog.
module spi_master_core #(
    parameter integer DATA_WIDTH  = 8,
    parameter integer FIFO_DEPTH  = 16,
    parameter integer NUM_CS      = 4,
    parameter integer SYNC_STAGES = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  en,
    input  wire                  tx_fifo_flush,
    input  wire                  rx_fifo_flush,
    input  wire                  loopback_en,
    input  wire                  err_cnt_clr,
    input  wire [15:0]           sclk_div,
    input  wire                  cpol,
    input  wire                  cpha,
    input  wire                  lsb_first,
    input  wire                  cs_hold,
    input  wire [2:0]            cs_sel,
    input  wire                  tx_wr_en,
    input  wire [DATA_WIDTH-1:0] tx_wr_data,
    input  wire                  rx_rd_en,
    output wire [DATA_WIDTH-1:0] rx_rd_data,
    output wire                  busy,
    output wire                  tx_full,
    output wire                  tx_empty,
    output wire                  tx_almost_full,
    output wire                  tx_almost_empty,
    output wire                  rx_full,
    output wire                  rx_empty,
    output wire                  rx_almost_full,
    output wire                  rx_almost_empty,
    output wire [15:0]           tx_count,
    output wire [15:0]           rx_count,
    input  wire [7:0]            err_clr,
    output wire [7:0]            err_status,
    output wire [15:0]           rx_ovf_cnt,
    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire [NUM_CS-1:0]     spi_cs_n
);
    spi_master_core_ext #(
        .DATA_WIDTH(DATA_WIDTH),
        .FIFO_DEPTH(FIFO_DEPTH),
        .NUM_CS(NUM_CS),
        .SYNC_STAGES(SYNC_STAGES)
    ) u_core (
        .clk(clk),
        .rst_n(rst_n),
        .en(en),
        .tx_fifo_flush(tx_fifo_flush),
        .rx_fifo_flush(rx_fifo_flush),
        .loopback_en(loopback_en),
        .err_cnt_clr(err_cnt_clr),
        .sclk_div(sclk_div),
        .cpol(cpol),
        .cpha(cpha),
        .lsb_first(lsb_first),
        .cs_hold(cs_hold),
        .cs_sel(cs_sel),
        .tx_wr_en(tx_wr_en),
        .tx_wr_data(tx_wr_data),
        .rx_rd_en(rx_rd_en),
        .rx_rd_data(rx_rd_data),
        .busy(busy),
        .tx_full(tx_full),
        .tx_empty(tx_empty),
        .tx_almost_full(tx_almost_full),
        .tx_almost_empty(tx_almost_empty),
        .rx_full(rx_full),
        .rx_empty(rx_empty),
        .rx_almost_full(rx_almost_full),
        .rx_almost_empty(rx_almost_empty),
        .tx_count(tx_count),
        .rx_count(rx_count),
        .err_clr(err_clr),
        .err_status(err_status),
        .rx_ovf_cnt(rx_ovf_cnt),
        .spi_sclk(spi_sclk),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .spi_cs_n(spi_cs_n),
        .timeout_cycles(32'd0)
    );
endmodule
