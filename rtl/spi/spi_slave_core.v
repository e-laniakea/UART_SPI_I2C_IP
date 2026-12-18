`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : spi_slave_core
// Purpose : System-clock-synchronous SPI Slave supporting all 4 (CPOL, CPHA)
//           modes, 8/16/32-bit words, MSB/LSB-first, registered-output FWFT
//           FIFOs, falling-edge CS entry (no mid-frame join), fast raw-CS
//           MISO tri-state release, TX underrun / CS abort detection, and
//           preloaded 32-bit down-counter CS watchdog.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module spi_slave_core #(
    parameter DATA_WIDTH  = 8,
    parameter FIFO_ADDR_W = 4,
    parameter SYNC_STAGES = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // Control & configuration
    input  wire                  en,
    input  wire                  tx_fifo_flush,
    input  wire                  rx_fifo_flush,
    input  wire                  cpol,
    input  wire                  cpha,
    input  wire                  lsb_first,
    input  wire [DATA_WIDTH-1:0] idle_fill,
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
    output wire [8:0]            evt_pulse, // [0]done [1]tx_ovf [2]rx_ovf [4]tx_udf [5]abort [6]timeout [8]fsm_err

    // Physical SPI pins
    input  wire                  spi_cs_n,
    input  wire                  spi_sclk,
    input  wire                  spi_mosi,
    output reg                   spi_miso_o,
    output wire                  spi_miso_oe_n
);
    localparam CNT_W          = FIFO_ADDR_W + 1;
    localparam [5:0] LAST_BIT = DATA_WIDTH - 1;

    localparam [1:0] ST_IDLE   = 2'b01;
    localparam [1:0] ST_ACTIVE = 2'b10;

    wire cs_n_sync, sclk_sync, mosi_sync;

    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b1)) u_cs_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_cs_n), .dout(cs_n_sync)
    );
    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b0)) u_sclk_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_sclk), .dout(sclk_sync)
    );
    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b0)) u_mosi_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_mosi), .dout(mosi_sync)
    );

    reg sclk_d, cs_n_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sclk_d <= 1'b0;
            cs_n_d <= 1'b1;
        end else begin
            sclk_d <= sclk_sync;
            cs_n_d <= cs_n_sync;
        end
    end

    wire cs_fall    =  cs_n_d & ~cs_n_sync;
    wire cs_settled = ~cs_n_d & ~cs_n_sync;
    wire sclk_rise  = ~sclk_d &  sclk_sync;
    wire sclk_fall  =  sclk_d & ~sclk_sync;

    `ATTR_FSM_SAFE
    reg [1:0]            state;
    reg                  cfg_cpol, cfg_cpha, cfg_lsb;
    reg [5:0]            bit_cnt;
    reg [DATA_WIDTH-1:0] tx_shreg;
    reg [DATA_WIDTH-1:0] rx_shreg;
    reg                  tx_pop;
    reg                  word_has_data;
    reg                  rx_push;
    reg [DATA_WIDTH-1:0] rx_push_data;
    reg                  tx_udf_p;
    reg                  abort_p;
    reg                  fsm_err_p;

    wire lead_edge   = cfg_cpol ? sclk_fall : sclk_rise;
    wire trail_edge  = cfg_cpol ? sclk_rise : sclk_fall;
    wire sample_edge = cs_settled & (cfg_cpha ? trail_edge : lead_edge);
    wire shift_edge  = cs_settled & (cfg_cpha ? lead_edge  : trail_edge);

    wire [DATA_WIDTH-1:0] tx_fifo_dout;
    wire                  tx_available = !tx_empty && !tx_fifo_flush;
    wire [DATA_WIDTH-1:0] next_word    = tx_available ? tx_fifo_dout : idle_fill;
    wire                  tx_fifo_ovf;
    wire                  rx_fifo_ovf;
    wire [CNT_W-1:0]      tx_cnt_raw;
    wire [CNT_W-1:0]      rx_cnt_raw;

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

    assign busy          = (state != ST_IDLE);
    assign spi_miso_oe_n = spi_cs_n | cs_n_sync | ~en | (state != ST_ACTIVE);
    assign tx_count      = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count      = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    reg busy_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) busy_d <= 1'b0;
        else        busy_d <= busy;
    end
    wire xfer_done_p = busy_d && !busy;

    wire [DATA_WIDTH-1:0] rx_next = cfg_lsb ?
        {mosi_sync, rx_shreg[DATA_WIDTH-1:1]} :
        {rx_shreg[DATA_WIDTH-2:0], mosi_sync};

    // Preloaded 32-bit down-counter for CS-low watchdog
    reg  [31:0] cs_to_cnt;
    wire        timeout_hit = (state == ST_ACTIVE) && en && !cs_n_sync &&
                              (timeout_cycles != 32'd0) && (cs_to_cnt <= 32'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cs_to_cnt <= 32'd0;
        end else if ((state != ST_ACTIVE) || (timeout_cycles == 32'd0)) begin
            cs_to_cnt <= timeout_cycles;
        end else if (cs_to_cnt > 32'd1) begin
            cs_to_cnt <= cs_to_cnt - 32'd1;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            cfg_cpol      <= 1'b0;
            cfg_cpha      <= 1'b0;
            cfg_lsb       <= 1'b0;
            bit_cnt       <= 6'd0;
            tx_shreg      <= {DATA_WIDTH{1'b0}};
            rx_shreg      <= {DATA_WIDTH{1'b0}};
            tx_pop        <= 1'b0;
            word_has_data <= 1'b0;
            rx_push       <= 1'b0;
            rx_push_data  <= {DATA_WIDTH{1'b0}};
            spi_miso_o    <= 1'b0;
            tx_udf_p      <= 1'b0;
            abort_p       <= 1'b0;
            fsm_err_p     <= 1'b0;
        end else begin
            tx_pop    <= 1'b0;
            rx_push   <= 1'b0;
            tx_udf_p  <= 1'b0;
            abort_p   <= 1'b0;
            fsm_err_p <= 1'b0;

            case (state)
                ST_IDLE: begin
                    bit_cnt <= 6'd0;
                    // Only enter on synchronized falling CS edge (prevents mid-frame join)
                    if (en && cs_fall) begin
                        cfg_cpol      <= cpol;
                        cfg_cpha      <= cpha;
                        cfg_lsb       <= lsb_first;
                        rx_shreg      <= {DATA_WIDTH{1'b0}};
                        word_has_data <= tx_available;
                        tx_shreg      <= next_word;
                        spi_miso_o    <= (!cpha) ? (lsb_first ? next_word[0] : next_word[DATA_WIDTH-1]) : 1'b0;
                        state         <= ST_ACTIVE;
                    end
                end

                ST_ACTIVE: begin
                    if (!en || cs_n_sync || timeout_hit) begin
                        if (cs_n_sync && (bit_cnt != 6'd0)) begin
                            abort_p <= 1'b1;
                        end
                        state <= ST_IDLE;
                    end else begin
                        if (tx_fifo_flush) begin
                            word_has_data <= 1'b0;
                        end

                        if (sample_edge) begin
                            if (bit_cnt == 6'd0) begin
                                tx_pop   <= word_has_data && !tx_fifo_flush;
                                tx_udf_p <= !word_has_data;
                            end
                            rx_shreg <= rx_next;
                            if (bit_cnt == LAST_BIT) begin
                                rx_push      <= 1'b1;
                                rx_push_data <= rx_next;
                                bit_cnt      <= 6'd0;
                            end else begin
                                bit_cnt <= bit_cnt + 6'd1;
                            end
                        end

                        if (shift_edge) begin
                            if (bit_cnt == 6'd0) begin
                                word_has_data <= tx_available;
                                tx_shreg      <= next_word;
                                spi_miso_o    <= cfg_lsb ? next_word[0] : next_word[DATA_WIDTH-1];
                            end else if (cfg_lsb) begin
                                spi_miso_o <= tx_shreg[1];
                                tx_shreg   <= {1'b0, tx_shreg[DATA_WIDTH-1:1]};
                            end else begin
                                spi_miso_o <= tx_shreg[DATA_WIDTH-2];
                                tx_shreg   <= {tx_shreg[DATA_WIDTH-2:0], 1'b0};
                            end
                        end
                    end
                end

                default: begin
                    fsm_err_p  <= 1'b1;
                    state      <= ST_IDLE;
                    bit_cnt    <= 6'd0;
                    spi_miso_o <= 1'b0;
                end
            endcase
        end
    end

    assign evt_pulse = {
        fsm_err_p,
        1'b0,
        timeout_hit,
        abort_p,
        tx_udf_p,
        1'b0,
        rx_fifo_ovf,
        tx_fifo_ovf,
        xfer_done_p
    };

endmodule
