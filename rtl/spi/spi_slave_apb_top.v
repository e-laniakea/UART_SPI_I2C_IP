`timescale 1ns/1ps
// =============================================================================
// Module : spi_slave_apb_top
// Purpose: AMBA APB3 slave wrapper around synchronous DO-254 SPI Slave core.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-SPIS-001..006
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module spi_slave_apb_top #(
    parameter integer DATA_WIDTH    = 8,
    parameter integer FIFO_DEPTH    = 16,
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

    // Physical SPI Slave Pins
    input  wire                  spi_cs_n,
    input  wire                  spi_sclk,
    input  wire                  spi_mosi,
    output wire                  spi_miso_o,
    output wire                  spi_miso_oe_n
);
    localparam [31:0] IP_ID_VAL = 32'h5353_0100; // "SS" v1.0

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

    reg                   ctrl_en;
    reg                   tx_flush_p;
    reg                   rx_flush_p;
    reg                   err_cnt_clr_p;
    reg                   cfg_cpol;
    reg                   cfg_cpha;
    reg                   cfg_lsb_first;
    reg  [15:0]           cfg_idle_fill;
    reg  [7:0]            err_clr_p;
    reg  [7:0]            irq_en_reg;
    reg  [31:0]           timeout_reg;

    wire                   tx_wr_en = apb_wr && (paddr[7:2] == 6'h08);
    wire                   rx_rd_en = apb_rd && (paddr[7:2] == 6'h09);
    wire [DATA_WIDTH-1:0]  rx_rd_data;

    wire                   busy;
    wire                   tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire                   rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0]            tx_count, rx_count;
    wire [7:0]             err_status;
    wire [15:0]            tx_udf_cnt, rx_ovf_cnt;

    wire [DATA_WIDTH-1:0]  idle_fill_ext;
    wire [31:0]            rx_rd_ext;

    generate
        if (DATA_WIDTH == 8) begin : G_FILL8
            assign idle_fill_ext = cfg_idle_fill[7:0];
        end else if (DATA_WIDTH == 16) begin : G_FILL16
            assign idle_fill_ext = cfg_idle_fill;
        end else begin : G_FILL32
            assign idle_fill_ext = {cfg_idle_fill, cfg_idle_fill};
        end

        if (DATA_WIDTH == 32) begin : G_RX32
            assign rx_rd_ext = rx_rd_data;
        end else begin : G_RXN
            assign rx_rd_ext = {{(32 - DATA_WIDTH){1'b0}}, rx_rd_data};
        end
    endgenerate

    spi_slave_core #(
        .DATA_WIDTH  (DATA_WIDTH),
        .FIFO_DEPTH  (FIFO_DEPTH),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl_en),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .err_cnt_clr    (err_cnt_clr_p),
        .cpol           (cfg_cpol),
        .cpha           (cfg_cpha),
        .lsb_first      (cfg_lsb_first),
        .idle_fill      (idle_fill_ext),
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
        .tx_udf_cnt     (tx_udf_cnt),
        .rx_ovf_cnt     (rx_ovf_cnt),
        .spi_cs_n       (spi_cs_n),
        .spi_sclk       (spi_sclk),
        .spi_mosi       (spi_mosi),
        .spi_miso_o     (spi_miso_o),
        .spi_miso_oe_n  (spi_miso_oe_n)
    );

    wire [7:0] irq_raw = {
        |err_status,
        ~busy,
        tx_almost_empty,
        rx_almost_full,
        rx_full,
        ~rx_empty,
        ~tx_full,
        tx_empty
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
            tx_flush_p    <= 1'b0;
            rx_flush_p    <= 1'b0;
            err_cnt_clr_p <= 1'b0;
            cfg_cpol      <= 1'b0;
            cfg_cpha      <= 1'b0;
            cfg_lsb_first <= 1'b0;
            cfg_idle_fill <= 16'hFFFF;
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
                    6'h01: begin
                        ctrl_en       <= pwdata[0];
                        tx_flush_p    <= pwdata[1];
                        rx_flush_p    <= pwdata[2];
                        err_cnt_clr_p <= pwdata[4];
                    end
                    6'h02: begin
                        cfg_cpol      <= pwdata[16];
                        cfg_cpha      <= pwdata[17];
                        cfg_lsb_first <= pwdata[18];
                        cfg_idle_fill <= pwdata[15:0];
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
                6'h01: prdata = {31'd0, ctrl_en};
                6'h02: prdata = {13'd0, cfg_lsb_first, cfg_cpha, cfg_cpol, cfg_idle_fill};
                6'h03: prdata = status_word;
                6'h04: prdata = 32'd0;
                6'h05: prdata = {24'd0, irq_en_reg};
                6'h06: prdata = {16'd0, irq_raw, irq_stat};
                6'h07: prdata = {tx_count, rx_count};
                6'h08: prdata = 32'd0;
                6'h09: prdata = rx_empty ? 32'd0 : rx_rd_ext;
                6'h0A: prdata = {rx_ovf_cnt, tx_udf_cnt};
                6'h0B: prdata = timeout_reg;
                default: pslverr = 1'b1;
            endcase
        end
    end

endmodule
