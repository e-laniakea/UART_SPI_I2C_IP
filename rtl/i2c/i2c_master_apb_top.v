`timescale 1ns/1ps
// =============================================================================
// Module : i2c_master_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 I2C Master core with reset
//          synchronizer, unified CSR map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and split open-drain I2C pins.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-I2CM-001..011
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module i2c_master_apb_top #(
    parameter integer FIFO_DEPTH    = 16,
    parameter integer SYNC_STAGES   = 2,
    parameter integer FILTER_STAGES = 3,
    parameter integer RESET_SYNC_EN = 1
) (
    input  wire        clk,
    input  wire        rst_n,

    // APB3 Slave Interface
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [7:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        pready,
    output reg         pslverr,

    output wire        irq,

    // Split open-drain I2C pins
    input  wire        scl_i,
    output wire        scl_o,
    output wire        scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output wire        sda_oe_n
);
    localparam [31:0] IP_ID_VAL = 32'h4932_0100; // "I2" v1.0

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
    reg         ctrl_stop_on_nack;
    reg         tx_flush_p;
    reg         rx_flush_p;
    reg         err_cnt_clr_p;
    reg  [15:0] cfg_prescale;
    reg  [7:0]  err_clr_p;
    reg  [7:0]  irq_en_reg;
    reg  [31:0] timeout_reg;

    wire        tx_wr_en = apb_wr && (paddr[7:2] == 6'h08);
    wire        rx_rd_en = apb_rd && (paddr[7:2] == 6'h09);
    wire [7:0]  rx_rd_data;

    wire        busy, bus_active;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [7:0]  err_status;
    wire [15:0] nack_err_cnt, timeout_err_cnt;

    i2c_master_core #(
        .FIFO_DEPTH    (FIFO_DEPTH),
        .SYNC_STAGES   (SYNC_STAGES),
        .FILTER_STAGES (FILTER_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl_en),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .err_cnt_clr    (err_cnt_clr_p),
        .stop_on_nack   (ctrl_stop_on_nack),
        .prescale       (cfg_prescale),
        .timeout_cycles (timeout_reg),
        .tx_wr_en       (tx_wr_en),
        .tx_wr_data     (pwdata[15:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .busy           (busy),
        .bus_active     (bus_active),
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
        .nack_err_cnt   (nack_err_cnt),
        .timeout_err_cnt(timeout_err_cnt),
        .scl_i          (scl_i),
        .scl_o          (scl_o),
        .scl_oe_n       (scl_oe_n),
        .sda_i          (sda_i),
        .sda_o          (sda_o),
        .sda_oe_n       (sda_oe_n)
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
        bus_active,
        busy
    };

    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            ctrl_en           <= 1'b0;
            ctrl_stop_on_nack <= 1'b1;
            tx_flush_p        <= 1'b0;
            rx_flush_p        <= 1'b0;
            err_cnt_clr_p     <= 1'b0;
            cfg_prescale      <= 16'd124; // ~100 kHz @ 50 MHz (4*125)
            err_clr_p         <= 8'd0;
            irq_en_reg        <= 8'd0;
            timeout_reg       <= 32'd0;
        end else begin
            tx_flush_p    <= 1'b0;
            rx_flush_p    <= 1'b0;
            err_cnt_clr_p <= 1'b0;
            err_clr_p     <= 8'd0;

            if (apb_wr) begin
                case (paddr[7:2])
                    6'h01: begin
                        ctrl_en           <= pwdata[0];
                        tx_flush_p        <= pwdata[1];
                        rx_flush_p        <= pwdata[2];
                        err_cnt_clr_p     <= pwdata[4];
                        ctrl_stop_on_nack <= pwdata[5];
                    end
                    6'h02: cfg_prescale <= pwdata[15:0];
                    6'h04: err_clr_p    <= pwdata[7:0];
                    6'h05: irq_en_reg   <= pwdata[7:0];
                    6'h0B: timeout_reg  <= pwdata;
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
                6'h01: prdata = {26'd0, ctrl_stop_on_nack, 4'd0, ctrl_en};
                6'h02: prdata = {16'd0, cfg_prescale};
                6'h03: prdata = status_word;
                6'h04: prdata = 32'd0;
                6'h05: prdata = {24'd0, irq_en_reg};
                6'h06: prdata = {16'd0, irq_raw, irq_stat};
                6'h07: prdata = {tx_count, rx_count};
                6'h08: prdata = 32'd0;
                6'h09: prdata = rx_empty ? 32'd0 : {24'd0, rx_rd_data};
                6'h0A: prdata = {timeout_err_cnt, nack_err_cnt};
                6'h0B: prdata = timeout_reg;
                default: pslverr = 1'b1;
            endcase
        end
    end

endmodule
