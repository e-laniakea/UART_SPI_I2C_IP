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
module spi_master_core #(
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
    input  wire [15:0]           sclk_div,      // Half-period = (sclk_div + 1) clk cycles; initial CS setup >= 6 clk cycles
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
    input  wire [7:0]            err_clr,       // W1C: [0]tx_ovf [1]rx_ovf [2]rx_udf [7]fsm_err
    output reg  [7:0]            err_status,
    output reg  [15:0]           rx_ovf_cnt,

    // Physical SPI Master Pins
    output reg                   spi_sclk,
    output reg                   spi_mosi,
    input  wire                  spi_miso,
    output reg  [NUM_CS-1:0]     spi_cs_n
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);
    localparam integer BIT_W = $clog2(DATA_WIDTH + 1);

    localparam [2:0] ST_IDLE     = 3'd0;
    localparam [2:0] ST_CS_SETUP = 3'd1;
    localparam [2:0] ST_SHIFT    = 3'd2;
    localparam [2:0] ST_CS_HOLD  = 3'd3;
    localparam [2:0] ST_CS_EXIT  = 3'd4;
    // States 3'd5..3'd7 intentionally unused for SEU detection

    // synthesis translate_off
    initial begin
        if (!(DATA_WIDTH == 8 || DATA_WIDTH == 16 || DATA_WIDTH == 32))
            $fatal(1, "spi_master_core: DATA_WIDTH (%0d) must be 8, 16, or 32", DATA_WIDTH);
        if (NUM_CS < 1 || NUM_CS > 8)
            $fatal(1, "spi_master_core: NUM_CS (%0d) must be 1..8", NUM_CS);
    end
    // synthesis translate_on

    (* fsm_safe_state = "default_state" *)
    reg [2:0]            state;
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
    reg [2:0]            cfg_cs_sel;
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
    wire                  miso_eff = loopback_en ? spi_mosi : miso_sync;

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

    function [NUM_CS-1:0] decode_cs_n;
        input [2:0] sel;
        reg [NUM_CS-1:0] mask;
        begin
            mask = {NUM_CS{1'b1}};
            if (sel < NUM_CS[2:0])
                mask[sel] = 1'b0;
            else
                mask[0] = 1'b0;
            decode_cs_n = mask;
        end
    endfunction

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
            cfg_cs_sel    <= 3'd0;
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

            case (state)
                ST_IDLE: begin
                    spi_sclk <= cpol;
                    spi_cs_n <= {NUM_CS{1'b1}};
                    div_cnt  <= 16'd0;
                    phase    <= 1'b0;
                    if (en && !tx_empty) begin
                        cfg_cpol   <= cpol;
                        cfg_cpha   <= cpha;
                        cfg_lsb    <= lsb_first;
                        cfg_cs_sel <= cs_sel;
                        // Keep initial CS setup >= 6 clk cycles for external slave 2-FF sync + IDLE->ACTIVE,
                        // while allowing full sclk_div range during ST_SHIFT.
                        eff_div    <= sclk_div;
                        setup_div  <= (sclk_div < 16'd5) ? 16'd5 : sclk_div;
                        tx_shreg   <= tx_fifo_dout;
                        rx_shreg   <= {DATA_WIDTH{1'b0}};
                        bit_cnt    <= {BIT_W{1'b0}};
                        tx_pop     <= 1'b1;
                        spi_sclk   <= cpol;
                        spi_cs_n   <= decode_cs_n(cs_sel);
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
                    if (en && cs_hold && !tx_empty) begin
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
        4'b0000,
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
