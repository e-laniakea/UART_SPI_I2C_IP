`timescale 1ns/1ps
// =============================================================================
// Module : spi_master_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 SPI Master core with reset
//          synchronizer, unified CSR map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and maskable interrupts.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-SPIM-001..009
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_master_apb_top #(
    parameter integer DATA_WIDTH    = 8,
    parameter integer FIFO_DEPTH    = 16,
    parameter integer NUM_CS        = 4,
    parameter integer SYNC_STAGES   = 2,
    parameter integer RESET_SYNC_EN = 1
) (
    input  wire                  clk,
    input  wire                  rst_n,

    // APB3 Slave Interface
    input  wire                  psel,
    input  wire                  penable,
    input  wire                  pwrite,
    input  wire [7:0]            paddr,
    input  wire [31:0]           pwdata,
    output reg  [31:0]           prdata,
    output wire                  pready,
    output reg                   pslverr,

    output wire                  irq,

    // Physical SPI Master Pins
    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire [NUM_CS-1:0]     spi_cs_n
);
    localparam [31:0] IP_ID_VAL = 32'h5350_0100; // "SP" v1.0

    wire sync_rst_n;
    wire rst_busy;

    generate
        if (RESET_SYNC_EN != 0) begin : G_RST_SYNC
            do254_rst_sync #(.STAGES(SYNC_STAGES)) u_rst_sync (
                .clk         (clk),
                .async_rst_n (rst_n),
                .sync_rst_n  (sync_rst_n),
                .rst_busy    (rst_busy)
            );
        end else begin : G_NO_RST_SYNC
            assign sync_rst_n = rst_n;
            assign rst_busy   = ~rst_n;
        end
    endgenerate

    wire apb_wr = psel && penable && pwrite && !rst_busy;
    wire apb_rd = psel && penable && !pwrite && !rst_busy;

    reg         ctrl_en;
    reg         ctrl_loopback;
    reg         ctrl_cs_hold;
    reg         tx_flush_p;
    reg         rx_flush_p;
    reg         err_cnt_clr_p;
    reg  [15:0] cfg_sclk_div;
    reg         cfg_cpol;
    reg         cfg_cpha;
    reg         cfg_lsb_first;
    reg  [2:0]  cfg_cs_sel;
    reg  [7:0]  err_clr_p;
    reg  [7:0]  irq_en_reg;
    reg  [31:0] timeout_reg;

    wire                   tx_wr_en = apb_wr && (paddr[7:2] == 6'h08);
    wire                   rx_rd_en = apb_rd && (paddr[7:2] == 6'h09);
    wire [DATA_WIDTH-1:0]  rx_rd_data;
    wire [31:0]            rx_rd_ext;

    generate
        if (DATA_WIDTH == 32) begin : G_RX32
            assign rx_rd_ext = rx_rd_data;
        end else begin : G_RXN
            assign rx_rd_ext = {{(32 - DATA_WIDTH){1'b0}}, rx_rd_data};
        end
    endgenerate

    wire                   busy;
    wire                   tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire                   rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0]            tx_count, rx_count;
    wire [7:0]             err_status;
    wire [15:0]            rx_ovf_cnt;

    spi_master_core #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_DEPTH  (FIFO_DEPTH),
        .NUM_CS      (NUM_CS),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl_en),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .loopback_en    (ctrl_loopback),
        .err_cnt_clr    (err_cnt_clr_p),
        .sclk_div       (cfg_sclk_div),
        .cpol           (cfg_cpol),
        .cpha           (cfg_cpha),
        .lsb_first      (cfg_lsb_first),
        .cs_hold        (ctrl_cs_hold),
        .cs_sel         (cfg_cs_sel),
        .tx_wr_en       (tx_wr_en),
        .tx_wr_data     (pwdata[DATA_WIDTH-1:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .busy           (busy),
        .tx_full        (tx_full),
        .tx_empty       (tx_empty),
        .tx_almost_full (tx_almost_full),
        .tx_almost_empty(tx_almost_empty),
        .rx_full        (rx_full),
        .rx_empty       (rx_empty),
        .rx_almost_full (rx_almost_full),
        .rx_almost_empty(rx_almost_empty),
        .tx_count       (tx_count),
        .rx_count       (rx_count),
        .err_clr        (err_clr_p),
        .err_status     (err_status),
        .rx_ovf_cnt     (rx_ovf_cnt),
        .spi_sclk       (spi_sclk),
        .spi_mosi       (spi_mosi),
        .spi_miso       (spi_miso),
        .spi_cs_n       (spi_cs_n)
    );

    wire [7:0] irq_raw = {
        |err_status,       // [7] error
        ~busy,             // [6] idle
        tx_almost_empty,   // [5]
        rx_almost_full,    // [4]
        rx_full,           // [3]
        ~rx_empty,         // [2] rx_avail
        ~tx_full,          // [1] tx_ready
        tx_empty           // [0] tx_empty
    };
    wire [7:0] irq_stat = irq_raw & irq_en_reg;

    assign irq    = |irq_stat;
    assign pready = 1'b1;

    wire [31:0] status_word = {
        8'd0,
        err_status,
        6'd0,
        rx_almost_empty,
        rx_almost_full,
        tx_almost_empty,
        tx_almost_full,
        rx_full,
        rx_empty,
        tx_full,
        tx_empty,
        1'b0,
        busy
    };

    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            ctrl_en       <= 1'b0;
            ctrl_loopback <= 1'b0;
            ctrl_cs_hold  <= 1'b0;
            tx_flush_p    <= 1'b0;
            rx_flush_p    <= 1'b0;
            err_cnt_clr_p <= 1'b0;
            cfg_sclk_div  <= 16'd4;
            cfg_cpol      <= 1'b0;
            cfg_cpha      <= 1'b0;
            cfg_lsb_first <= 1'b0;
            cfg_cs_sel    <= 3'd0;
            err_clr_p     <= 8'd0;
            irq_en_reg    <= 8'd0;
            timeout_reg   <= 32'd0;
        end else begin
            tx_flush_p    <= 1'b0;
            rx_flush_p    <= 1'b0;
            err_cnt_clr_p <= 1'b0;
            err_clr_p     <= 8'd0;

            if (apb_wr) begin
                case (paddr[7:2])
                    6'h01: begin // 0x04 CTRL
                        ctrl_en       <= pwdata[0];
                        tx_flush_p    <= pwdata[1];
                        rx_flush_p    <= pwdata[2];
                        ctrl_loopback <= pwdata[3];
                        err_cnt_clr_p <= pwdata[4];
                        ctrl_cs_hold  <= pwdata[5];
                    end
                    6'h02: begin // 0x08 CFG
                        cfg_sclk_div  <= pwdata[15:0];
                        cfg_cpol      <= pwdata[16];
                        cfg_cpha      <= pwdata[17];
                        cfg_lsb_first <= pwdata[18];
                        cfg_cs_sel    <= pwdata[21:19];
                    end
                    6'h04: err_clr_p   <= pwdata[7:0];
                    6'h05: irq_en_reg  <= pwdata[7:0];
                    6'h0B: timeout_reg <= pwdata;
                    default: ;
                endcase
            end
        end
    end

    always @(*) begin
        prdata  = 32'd0;
        pslverr = 1'b0;
        if (psel) begin
            case (paddr[7:2])
                6'h00: prdata = IP_ID_VAL;
                6'h01: prdata = {26'd0, ctrl_cs_hold, 1'b0, ctrl_loopback, 2'b00, ctrl_en};
                6'h02: prdata = {10'd0, cfg_cs_sel, cfg_lsb_first, cfg_cpha, cfg_cpol, cfg_sclk_div};
                6'h03: prdata = status_word;
                6'h04: prdata = 32'd0;
                6'h05: prdata = {24'd0, irq_en_reg};
                6'h06: prdata = {16'd0, irq_raw, irq_stat};
                6'h07: prdata = {tx_count, rx_count};
                6'h08: prdata = 32'd0;
                6'h09: prdata = rx_empty ? 32'd0 : rx_rd_ext;
                6'h0A: prdata = {16'd0, rx_ovf_cnt};
                6'h0B: prdata = timeout_reg;
                default: pslverr = 1'b1;
            endcase
        end
    end

endmodule
