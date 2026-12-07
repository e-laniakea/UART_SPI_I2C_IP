`timescale 1ns/1ps
// =============================================================================
// Module : uart_apb_top
// Purpose: AMBA APB3 slave wrapper around DO-254 UART core with reset bridge,
//          standardized CSR register map (0x00..0x2C), single-cycle pready,
//          pslverr on unmapped offsets, and maskable interrupts.
// Requirements: REQ-COM-001, REQ-COM-005..007, REQ-UART-001..010
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_apb_top #(
    parameter integer FIFO_DEPTH     = 16,
    parameter integer SYNC_STAGES    = 2,
    parameter integer RESET_SYNC_EN  = 1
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

    // Serial Physical Pins
    input  wire        rxd,
    output wire        txd
);
    localparam [31:0] IP_ID_VAL = 32'h5541_0100; // "UA" v1.0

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
    reg         tx_flush_p;
    reg         rx_flush_p;
    reg         err_cnt_clr_p;
    reg  [15:0] cfg_baud_div;
    reg  [1:0]  cfg_data_bits;
    reg         cfg_parity_en;
    reg         cfg_parity_odd;
    reg         cfg_stop_bits;
    reg  [7:0]  err_clr_p;
    reg  [7:0]  irq_en_reg;
    reg  [31:0] timeout_reg;

    wire        tx_wr_en = apb_wr && (paddr[7:2] == 6'h08); // 0x20 TX_DATA
    wire        rx_rd_en = apb_rd && (paddr[7:2] == 6'h09); // 0x24 RX_DATA
    wire [7:0]  rx_rd_data;

    wire        tx_busy, rx_busy;
    wire        tx_full, tx_empty, tx_almost_full, tx_almost_empty;
    wire        rx_full, rx_empty, rx_almost_full, rx_almost_empty;
    wire [15:0] tx_count, rx_count;
    wire [7:0]  err_status;
    wire [15:0] parity_err_cnt, frame_err_cnt;

    uart_core #(
        .FIFO_DEPTH  (FIFO_DEPTH),
        .SYNC_STAGES (SYNC_STAGES)
    ) u_core (
        .clk            (clk),
        .rst_n          (sync_rst_n),
        .en             (ctrl_en),
        .tx_fifo_flush  (tx_flush_p),
        .rx_fifo_flush  (rx_flush_p),
        .loopback_en    (ctrl_loopback),
        .err_cnt_clr    (err_cnt_clr_p),
        .baud_div       (cfg_baud_div),
        .data_bits      (cfg_data_bits),
        .parity_en      (cfg_parity_en),
        .parity_odd     (cfg_parity_odd),
        .stop_bits      (cfg_stop_bits),
        .timeout_cycles (timeout_reg),
        .tx_wr_en       (tx_wr_en),
        .tx_wr_data     (pwdata[7:0]),
        .rx_rd_en       (rx_rd_en),
        .rx_rd_data     (rx_rd_data),
        .tx_busy        (tx_busy),
        .rx_busy        (rx_busy),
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
        .parity_err_cnt (parity_err_cnt),
        .frame_err_cnt  (frame_err_cnt),
        .rxd            (rxd),
        .txd            (txd)
    );

    wire [7:0] irq_raw = {
        |err_status,       // [7] combined error
        err_status[6],     // [6] rx_timeout
        tx_almost_empty,   // [5]
        rx_almost_full,    // [4]
        rx_full,           // [3]
        ~rx_empty,         // [2] rx_data_avail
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
        rx_busy,
        tx_busy
    };

    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            ctrl_en       <= 1'b0;
            ctrl_loopback <= 1'b0;
            tx_flush_p    <= 1'b0;
            rx_flush_p    <= 1'b0;
            err_cnt_clr_p <= 1'b0;
            cfg_baud_div  <= 16'd26; // Default ~115200 @ 50 MHz (16*27)
            cfg_data_bits <= 2'b11;  // 8-bit
            cfg_parity_en <= 1'b0;
            cfg_parity_odd<= 1'b0;
            cfg_stop_bits <= 1'b0;   // 1 stop bit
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
                    end
                    6'h02: begin // 0x08 CFG
                        cfg_baud_div   <= pwdata[15:0];
                        cfg_data_bits  <= pwdata[17:16];
                        cfg_parity_en  <= pwdata[18];
                        cfg_parity_odd <= pwdata[19];
                        cfg_stop_bits  <= pwdata[20];
                    end
                    6'h04: err_clr_p   <= pwdata[7:0]; // 0x10 ERR_CLR
                    6'h05: irq_en_reg  <= pwdata[7:0]; // 0x14 IRQ_EN
                    6'h0B: timeout_reg <= pwdata;      // 0x2C TIMEOUT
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
                6'h01: prdata = {28'd0, ctrl_loopback, 2'b00, ctrl_en};
                6'h02: prdata = {11'd0, cfg_stop_bits, cfg_parity_odd, cfg_parity_en, cfg_data_bits, cfg_baud_div};
                6'h03: prdata = status_word;
                6'h04: prdata = 32'd0;
                6'h05: prdata = {24'd0, irq_en_reg};
                6'h06: prdata = {16'd0, irq_raw, irq_stat};
                6'h07: prdata = {tx_count, rx_count};
                6'h08: prdata = 32'd0;
                6'h09: prdata = rx_empty ? 32'd0 : {24'd0, rx_rd_data};
                6'h0A: prdata = {frame_err_cnt, parity_err_cnt};
                6'h0B: prdata = timeout_reg;
                default: pslverr = 1'b1;
            endcase
        end
    end

endmodule
