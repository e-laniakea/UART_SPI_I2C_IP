`timescale 1ns/1ps
// =============================================================================
// Module : spi_slave_core
// Purpose: 100% system-clock-synchronous SPI Slave with 2-FF synchronizers on
//          CS_n, SCLK, and MOSI (no derived SCLK clock domain). Supports all 4
//          (CPOL, CPHA) modes, MSB/LSB-first, TX/RX FWFT FIFOs, MISO tri-state
//          enable, TX underrun / RX overrun flags, clean CS abort, and SEU
//          FSM fault recovery. Requires f_clk >= 8 * f_sclk.
// Requirements: REQ-SPIS-001..006
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_slave_core #(
    parameter integer DATA_WIDTH  = 8,
    parameter integer FIFO_DEPTH  = 16,
    parameter integer SYNC_STAGES = 2
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // Control & configuration
    input  wire                  en,
    input  wire                  tx_fifo_flush,
    input  wire                  rx_fifo_flush,
    input  wire                  err_cnt_clr,
    input  wire                  cpol,
    input  wire                  cpha,
    input  wire                  lsb_first,
    input  wire [DATA_WIDTH-1:0] idle_fill,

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
    input  wire [7:0]            err_clr,    // W1C: [0]tx_ovf [1]rx_ovf [2]rx_udf [3]tx_udf [4]abort [7]fsm
    output reg  [7:0]            err_status,
    output reg  [15:0]           tx_udf_cnt,
    output reg  [15:0]           rx_ovf_cnt,

    // Physical SPI Slave Pins
    input  wire                  spi_cs_n,
    input  wire                  spi_sclk,
    input  wire                  spi_mosi,
    output reg                   spi_miso_o,
    output wire                  spi_miso_oe_n
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);
    localparam integer BIT_W = $clog2(DATA_WIDTH + 1);

    localparam [1:0] ST_IDLE   = 2'd0;
    localparam [1:0] ST_ACTIVE = 2'd1;
    localparam [1:0] ST_DONE   = 2'd2;
    // State 2'd3 intentionally unused for SEU detection

    // synthesis translate_off
    initial begin
        if (!(DATA_WIDTH == 8 || DATA_WIDTH == 16 || DATA_WIDTH == 32))
            $fatal(1, "spi_slave_core: DATA_WIDTH (%0d) must be 8, 16, or 32", DATA_WIDTH);
    end
    // synthesis translate_on

    wire cs_n_sync, sclk_sync, mosi_sync;

    wire cpol_rst = 1'b0;
    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(1)) u_cs_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_cs_n), .dout(cs_n_sync)
    );
    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(0)) u_sclk_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_sclk), .dout(sclk_sync)
    );
    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(0)) u_mosi_sync (
        .clk(clk), .rst_n(rst_n), .din(spi_mosi), .dout(mosi_sync)
    );

    reg sclk_d;
    reg cs_n_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sclk_d <= cpol_rst;
            cs_n_d <= 1'b1;
        end else begin
            sclk_d <= sclk_sync;
            cs_n_d <= cs_n_sync;
        end
    end

    wire sclk_rise  = ~sclk_d &  sclk_sync;
    wire sclk_fall  =  sclk_d & ~sclk_sync;
    wire cs_fall    =  cs_n_d & ~cs_n_sync;

    // Track idle SCLK polarity across CS_n edges cleanly (use live cpol instead of fixed 0)
    wire cs_settled = !cs_n_sync && !cs_n_d;
    wire lead_edge  = cpol ? sclk_fall : sclk_rise;
    wire trail_edge = cpol ? sclk_rise : sclk_fall;
    wire sample_edge = cs_settled & (cpha ? trail_edge : lead_edge);
    wire shift_edge  = cs_settled & (cpha ? lead_edge  : trail_edge);

    (* fsm_safe_state = "default_state" *)
    reg [1:0]            state;
    reg [BIT_W-1:0]      bit_cnt;
    reg [DATA_WIDTH-1:0] tx_shreg;
    reg [DATA_WIDTH-1:0] rx_shreg;
    reg                  tx_pop;
    reg                  rx_push;
    reg [DATA_WIDTH-1:0] rx_push_data;
    reg                  tx_underrun_p;
    reg                  abort_p;
    reg                  fsm_err_p;

    wire [DATA_WIDTH-1:0] tx_fifo_dout;
    wire                  tx_fifo_ovf;
    wire                  rx_fifo_ovf;
    wire                  rx_fifo_udf;
    wire [CNT_W-1:0]      tx_cnt_raw;
    wire [CNT_W-1:0]      rx_cnt_raw;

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

    assign busy          = (state != ST_IDLE);
    assign spi_miso_oe_n = ~en | cs_n_sync;
    assign tx_count      = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count      = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    wire [DATA_WIDTH-1:0] rx_next = lsb_first ?
        {mosi_sync, rx_shreg[DATA_WIDTH-1:1]} :
        {rx_shreg[DATA_WIDTH-2:0], mosi_sync};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= ST_IDLE;
            bit_cnt       <= {BIT_W{1'b0}};
            tx_shreg      <= {DATA_WIDTH{1'b0}};
            rx_shreg      <= {DATA_WIDTH{1'b0}};
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            rx_push_data  <= {DATA_WIDTH{1'b0}};
            spi_miso_o    <= 1'b0;
            tx_underrun_p <= 1'b0;
            abort_p       <= 1'b0;
            fsm_err_p     <= 1'b0;
        end else begin
            tx_pop        <= 1'b0;
            rx_push       <= 1'b0;
            tx_underrun_p <= 1'b0;
            abort_p       <= 1'b0;
            fsm_err_p     <= 1'b0;

            case (state)
                ST_IDLE: begin
                    bit_cnt <= {BIT_W{1'b0}};
                    if (en && (cs_fall || !cs_n_sync)) begin
                        rx_shreg <= {DATA_WIDTH{1'b0}};
                        if (!tx_empty) begin
                            tx_shreg   <= tx_fifo_dout;
                            tx_pop     <= 1'b1;
                            spi_miso_o <= (!cpha) ? (lsb_first ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1]) : 1'b0;
                        end else begin
                            tx_shreg      <= idle_fill;
                            tx_underrun_p <= 1'b1;
                            spi_miso_o    <= (!cpha) ? (lsb_first ? idle_fill[0] : idle_fill[DATA_WIDTH-1]) : 1'b0;
                        end
                        state <= ST_ACTIVE;
                    end
                end

                ST_ACTIVE: begin
                    if (!en || cs_n_sync) begin
                        if (bit_cnt != {BIT_W{1'b0}})
                            abort_p <= 1'b1;
                        state <= ST_IDLE;
                    end else begin
                        if (sample_edge) begin
                            rx_shreg <= rx_next;
                            if (bit_cnt == (DATA_WIDTH[BIT_W-1:0] - 1'b1)) begin
                                rx_push      <= 1'b1;
                                rx_push_data <= rx_next;
                                bit_cnt      <= {BIT_W{1'b0}};
                                if (cpha) begin
                                    state <= ST_DONE;
                                end else if (!tx_empty) begin
                                    tx_shreg   <= tx_fifo_dout;
                                    tx_pop     <= 1'b1;
                                    spi_miso_o <= lsb_first ? tx_fifo_dout[0] : tx_fifo_dout[DATA_WIDTH-1];
                                end else begin
                                    tx_shreg      <= idle_fill;
                                    tx_underrun_p <= 1'b1;
                                    spi_miso_o    <= lsb_first ? idle_fill[0] : idle_fill[DATA_WIDTH-1];
                                end
                            end else begin
                                bit_cnt <= bit_cnt + 1'b1;
                            end
                        end

                        if (shift_edge) begin
                            if (cpha && (bit_cnt == {BIT_W{1'b0}})) begin
                                // CPHA=1 bit 0 leading edge: drive MSB/LSB of preloaded tx_shreg
                                spi_miso_o <= lsb_first ? tx_shreg[0] : tx_shreg[DATA_WIDTH-1];
                            end else if (!cpha && (bit_cnt == {BIT_W{1'b0}})) begin
                                // CPHA=0 trailing edge after bit 7 sample wrapped bit_cnt back to 0:
                                // tx_shreg was already preloaded for next byte; bit 0 is already driven.
                            end else if (lsb_first) begin
                                spi_miso_o <= tx_shreg[1];
                                tx_shreg   <= {1'b0, tx_shreg[DATA_WIDTH-1:1]};
                            end else begin
                                spi_miso_o <= tx_shreg[DATA_WIDTH-2];
                                tx_shreg   <= {tx_shreg[DATA_WIDTH-2:0], 1'b0};
                            end
                        end
                    end
                end

                ST_DONE: begin
                    if (!en || cs_n_sync) begin
                        state <= ST_IDLE;
                    end else begin
                        // Immediately preload next word for back-to-back CPHA=1 transfers while CS stays low.
                        // Wait in ST_ACTIVE without waiting for shift_edge; bit_cnt==0 on leading edge will drive bit 0.
                        if (!tx_empty) begin
                            tx_shreg <= tx_fifo_dout;
                            tx_pop   <= 1'b1;
                        end else begin
                            tx_shreg      <= idle_fill;
                            tx_underrun_p <= 1'b1;
                        end
                        state <= ST_ACTIVE;
                    end
                end

                default: begin
                    state      <= ST_IDLE;
                    bit_cnt    <= {BIT_W{1'b0}};
                    spi_miso_o <= 1'b0;
                    fsm_err_p  <= 1'b1;
                end
            endcase
        end
    end

    wire [7:0] err_events = {
        fsm_err_p,
        2'b00,
        abort_p,
        tx_underrun_p,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf
    };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            err_status <= 8'd0;
            tx_udf_cnt <= 16'd0;
            rx_ovf_cnt <= 16'd0;
        end else begin
            err_status <= (err_status & ~err_clr) | err_events;
            if (err_cnt_clr) begin
                tx_udf_cnt <= 16'd0;
                rx_ovf_cnt <= 16'd0;
            end else begin
                if (tx_underrun_p && (tx_udf_cnt != 16'hFFFF))
                    tx_udf_cnt <= tx_udf_cnt + 16'd1;
                if (rx_fifo_ovf && (rx_ovf_cnt != 16'hFFFF))
                    rx_ovf_cnt <= rx_ovf_cnt + 16'd1;
            end
        end
    end

endmodule
