`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : spi_master_core
// Purpose : Full-duplex SPI Master supporting all 4 (CPOL, CPHA) modes,
//           8/16/32-bit words, MSB/LSB-first, 1..8 CS lines, TRUE cs_hold
//           (holds CS across empty FIFO until deasserted), zero-gap back-to-back
//           bursts, internal loopback, parameterized setup floor, and 32-bit
//           preloaded down-counter CS watchdog.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module spi_master_core #(
    parameter DATA_WIDTH  = 8,
    parameter FIFO_ADDR_W = 4,
    parameter NUM_CS      = 4,
    parameter SYNC_STAGES = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // Control & configuration
    input  wire                  en,
    input  wire                  tx_fifo_flush,
    input  wire                  rx_fifo_flush,
    input  wire                  loopback_en,
    input  wire [15:0]           sclk_div,
    input  wire                  cpol,
    input  wire                  cpha,
    input  wire                  lsb_first,
    input  wire                  cs_hold,
    input  wire [2:0]            cs_sel,
    input  wire [31:0]           timeout_cycles,

    // FIFO data interface
    input  wire                  tx_wr_en,
    input  wire [DATA_WIDTH-1:0] tx_wr_data,
    input  wire                  rx_rd_en,
    output wire [DATA_WIDTH-1:0] rx_rd_data,

    // Status & single-cycle event pulses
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
    output wire [8:0]            evt_pulse, // [0]done [1]tx_ovf [2]rx_ovf [4]bad_cs [5]timeout [8]fsm_err

    // Physical SPI pins
    output reg                   spi_sclk,
    output reg                   spi_mosi,
    input  wire                  spi_miso,
    output reg  [NUM_CS-1:0]     spi_cs_n
);
    localparam CNT_W      = FIFO_ADDR_W + 1;
    localparam [5:0] LAST_BIT  = DATA_WIDTH - 1;
    localparam [15:0] SYNC_MIN = SYNC_STAGES;
    localparam [15:0] SETUP_MIN = (2 * SYNC_STAGES) + 1;

    localparam [4:0] ST_IDLE     = 5'b0_0001;
    localparam [4:0] ST_CS_SETUP = 5'b0_0010;
    localparam [4:0] ST_SHIFT    = 5'b0_0100;
    localparam [4:0] ST_CS_HOLD  = 5'b0_1000;
    localparam [4:0] ST_CS_EXIT  = 5'b1_0000;

    `ATTR_FSM_SAFE
    reg [4:0]            state;
    reg                  fsm_err_p;
    reg [15:0]           div_cnt;
    reg [15:0]           eff_div;
    reg [5:0]            bit_cnt;
    reg [DATA_WIDTH-1:0] tx_shreg;
    reg [DATA_WIDTH-1:0] rx_shreg;
    reg                  phase;
    reg                  cfg_cpol;
    reg                  cfg_cpha;
    reg                  cfg_lsb;
    reg                  cfg_loopback;

    reg                  tx_pop;
    reg                  rx_push;
    reg [DATA_WIDTH-1:0] rx_push_data;

    wire [DATA_WIDTH-1:0] tx_fifo_dout;
    wire                  tx_fifo_ovf;
    wire                  rx_fifo_ovf;
    wire [CNT_W-1:0]      tx_cnt_raw;
    wire [CNT_W-1:0]      rx_cnt_raw;

    wire miso_sync;
    wire miso_eff = cfg_loopback ? spi_mosi : miso_sync;

    sync_1bit #(
        .STAGES    (SYNC_STAGES),
        .RESET_VAL (1'b0)
    ) u_miso_sync (
        .clk   (clk),
        .rst_n (rst_n),
        .din   (spi_miso),
        .dout  (miso_sync)
    );

    sync_fifo #(
        .DATA_WIDTH (DATA_WIDTH),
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
        .DATA_WIDTH (DATA_WIDTH),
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

    assign busy     = (state != ST_IDLE);
    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    // Done event pulse on busy falling edge
    reg busy_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) busy_d <= 1'b0;
        else        busy_d <= busy;
    end
    wire xfer_done_p = busy_d && !busy;

    wire [7:0]        cs_mask       = 8'h01 << cs_sel;
    wire [NUM_CS-1:0] selected_n    = ~cs_mask[NUM_CS-1:0];
    wire              tx_pending    = en && !tx_empty && !tx_fifo_flush && !tx_pop;
    wire              bad_cs        = (state == ST_IDLE) && tx_pending && (&selected_n);
    wire              same_target   = cs_hold && en && (spi_cs_n == selected_n);

    wire [15:0] requested_div = (!loopback_en && (sclk_div < SYNC_MIN)) ? SYNC_MIN : sclk_div;
    wire [15:0] init_setup    = (requested_div < SETUP_MIN) ? SETUP_MIN : requested_div;

    wire [DATA_WIDTH-1:0] rx_shifted_next = cfg_lsb ?
        {miso_eff, rx_shreg[DATA_WIDTH-1:1]} :
        {rx_shreg[DATA_WIDTH-2:0], miso_eff};

    // Preloaded 32-bit down-counter for continuous CS-low watchdog
    reg  [31:0] cs_to_cnt;
    wire        cs_active   = (state == ST_CS_SETUP) || (state == ST_SHIFT) || (state == ST_CS_HOLD);
    wire        cs_release  = (state == ST_CS_HOLD) && (div_cnt == 16'd0) && !same_target;
    wire        timeout_hit = cs_active && !cs_release && (timeout_cycles != 32'd0) &&
                              (cs_to_cnt <= 32'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cs_to_cnt <= 32'd0;
        end else if (!cs_active || (timeout_cycles == 32'd0)) begin
            cs_to_cnt <= timeout_cycles;
        end else if (cs_to_cnt > 32'd1) begin
            cs_to_cnt <= cs_to_cnt - 32'd1;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            div_cnt      <= 16'd0;
            eff_div      <= 16'd4;
            bit_cnt      <= 6'd0;
            tx_shreg     <= {DATA_WIDTH{1'b0}};
            rx_shreg     <= {DATA_WIDTH{1'b0}};
            phase        <= 1'b0;
            cfg_cpol     <= 1'b0;
            cfg_cpha     <= 1'b0;
            cfg_lsb      <= 1'b0;
            cfg_loopback <= 1'b0;
            tx_pop       <= 1'b0;
            rx_push      <= 1'b0;
            rx_push_data <= {DATA_WIDTH{1'b0}};
            spi_sclk     <= 1'b0;
            spi_mosi     <= 1'b0;
            spi_cs_n     <= {NUM_CS{1'b1}};
            fsm_err_p    <= 1'b0;
        end else begin
            tx_pop    <= 1'b0;
            rx_push   <= 1'b0;
            fsm_err_p <= 1'b0;

            if (timeout_hit) begin
                spi_cs_n <= {NUM_CS{1'b1}};
                spi_sclk <= cfg_cpol;
                spi_mosi <= 1'b0;
                div_cnt  <= eff_div;
                state    <= ST_CS_EXIT;
            end else case (state)
                ST_IDLE: begin
                    spi_sclk <= cpol;
                    spi_cs_n <= {NUM_CS{1'b1}};
                    phase    <= 1'b0;
                    // Wait 1 clk with CS high if CPOL just changed
                    if (tx_pending && !bad_cs && (spi_sclk == cpol)) begin
                        cfg_cpol     <= cpol;
                        cfg_cpha     <= cpha;
                        cfg_lsb      <= lsb_first;
                        cfg_loopback <= loopback_en;
                        eff_div      <= requested_div;
                        div_cnt      <= init_setup;
                        tx_shreg     <= tx_fifo_dout;
                        rx_shreg     <= {DATA_WIDTH{1'b0}};
                        bit_cnt      <= 6'd0;
                        tx_pop       <= 1'b1;
                        spi_cs_n     <= selected_n;
                        spi_mosi     <= (!cpha) ? (lsb_first ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1]) : 1'b0;
                        state        <= ST_CS_SETUP;
                    end
                end

                ST_CS_SETUP: begin
                    if (div_cnt == 16'd0) begin
                        div_cnt  <= eff_div;
                        spi_sclk <= ~cfg_cpol; // Leading edge for both CPHA=0 and CPHA=1
                        if (!cfg_cpha) begin
                            rx_shreg <= rx_shifted_next;
                            phase    <= 1'b1;
                        end else begin
                            spi_mosi <= cfg_lsb ? tx_shreg[0] : tx_shreg[DATA_WIDTH-1];
                            phase    <= 1'b0;
                        end
                        state <= ST_SHIFT;
                    end else begin
                        div_cnt <= div_cnt - 16'd1;
                    end
                end

                ST_SHIFT: begin
                    if (div_cnt == 16'd0) begin
                        div_cnt <= eff_div;
                        if (!cfg_cpha) begin
                            // CPHA=0: phase=0 is leading (sample), phase=1 is trailing (shift)
                            if (!phase) begin
                                spi_sclk <= ~cfg_cpol;
                                rx_shreg <= rx_shifted_next;
                                phase    <= 1'b1;
                            end else begin
                                spi_sclk <= cfg_cpol;
                                if (bit_cnt == LAST_BIT) begin
                                    rx_push      <= 1'b1;
                                    rx_push_data <= rx_shreg;
                                    if (tx_pending && same_target) begin
                                        // Zero-gap seamless burst
                                        tx_shreg <= tx_fifo_dout;
                                        rx_shreg <= {DATA_WIDTH{1'b0}};
                                        bit_cnt  <= 6'd0;
                                        phase    <= 1'b0;
                                        tx_pop   <= 1'b1;
                                        spi_mosi <= cfg_lsb ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1];
                                    end else begin
                                        state <= ST_CS_HOLD;
                                    end
                                end else begin
                                    bit_cnt <= bit_cnt + 6'd1;
                                    phase   <= 1'b0;
                                    if (cfg_lsb) begin
                                        tx_shreg <= {1'b0, tx_shreg[DATA_WIDTH-1:1]};
                                        spi_mosi <= tx_shreg[1];
                                    end else begin
                                        tx_shreg <= {tx_shreg[DATA_WIDTH-2:0], 1'b0};
                                        spi_mosi <= tx_shreg[DATA_WIDTH-2];
                                    end
                                end
                            end
                        end else begin
                            // CPHA=1: phase=0 is trailing (sample), phase=1 is leading (shift)
                            if (!phase) begin
                                spi_sclk <= cfg_cpol;
                                rx_shreg <= rx_shifted_next;
                                phase    <= 1'b1;
                                if (bit_cnt == LAST_BIT) begin
                                    rx_push      <= 1'b1;
                                    rx_push_data <= rx_shifted_next;
                                end
                            end else begin
                                if (bit_cnt == LAST_BIT) begin
                                    if (tx_pending && same_target) begin
                                        // Zero-gap seamless burst
                                        tx_shreg <= tx_fifo_dout;
                                        rx_shreg <= {DATA_WIDTH{1'b0}};
                                        bit_cnt  <= 6'd0;
                                        phase    <= 1'b0;
                                        tx_pop   <= 1'b1;
                                        spi_sclk <= ~cfg_cpol;
                                        spi_mosi <= cfg_lsb ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1];
                                    end else begin
                                        div_cnt <= 16'd0;
                                        state   <= ST_CS_HOLD;
                                    end
                                end else begin
                                    bit_cnt  <= bit_cnt + 6'd1;
                                    phase    <= 1'b0;
                                    spi_sclk <= ~cfg_cpol;
                                    if (cfg_lsb) begin
                                        tx_shreg <= {1'b0, tx_shreg[DATA_WIDTH-1:1]};
                                        spi_mosi <= tx_shreg[1];
                                    end else begin
                                        tx_shreg <= {tx_shreg[DATA_WIDTH-2:0], 1'b0};
                                        spi_mosi <= tx_shreg[DATA_WIDTH-2];
                                    end
                                end
                            end
                        end
                    end else begin
                        div_cnt <= div_cnt - 16'd1;
                    end
                end

                ST_CS_HOLD: begin
                    spi_sclk <= cfg_cpol;
                    if (div_cnt != 16'd0) begin
                        div_cnt <= div_cnt - 16'd1;
                    end else if (same_target) begin
                        // True CS hold: stay selected even while TX FIFO is empty
                        if (tx_pending) begin
                            tx_shreg <= tx_fifo_dout;
                            rx_shreg <= {DATA_WIDTH{1'b0}};
                            bit_cnt  <= 6'd0;
                            phase    <= 1'b0;
                            tx_pop   <= 1'b1;
                            div_cnt  <= eff_div;
                            spi_mosi <= cfg_lsb ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1];
                            if (cfg_cpha) begin
                                spi_sclk <= ~cfg_cpol;
                            end
                            state <= ST_SHIFT;
                        end
                    end else begin
                        spi_cs_n <= {NUM_CS{1'b1}};
                        div_cnt  <= eff_div;
                        state    <= ST_CS_EXIT;
                    end
                end

                ST_CS_EXIT: begin
                    spi_cs_n <= {NUM_CS{1'b1}};
                    spi_sclk <= cfg_cpol;
                    if (div_cnt == 16'd0) begin
                        state <= ST_IDLE;
                    end else begin
                        div_cnt <= div_cnt - 16'd1;
                    end
                end

                default: begin
                    fsm_err_p <= 1'b1;
                    state     <= ST_IDLE;
                    div_cnt   <= 16'd0;
                    spi_sclk  <= cpol;
                    spi_mosi  <= 1'b0;
                    spi_cs_n  <= {NUM_CS{1'b1}};
                end
            endcase
        end
    end

    assign evt_pulse = {
        fsm_err_p,
        2'b00,
        timeout_hit,
        bad_cs,
        1'b0,
        rx_fifo_ovf,
        tx_fifo_ovf,
        xfer_done_p
    };

endmodule
