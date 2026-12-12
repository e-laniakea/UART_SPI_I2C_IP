`timescale 1ns/1ps
// Shared APB3 register bank. Protocol wrappers define masks, defaults and
// the two protocol-specific status bits. Pulses never read back as ones.
module serial_apb_regs #(
    parameter [31:0] IP_ID = 0,
    parameter [5:0] CTRL_MASK = 1, CTRL_RESET = 0,
    parameter [31:0] CFG_MASK = 0, CFG_RESET = 0,
    parameter integer SYNC_STAGES = 2, RESET_SYNC_EN = 1
) (
    input wire clk, rst_n, psel, penable, pwrite,
    input wire [7:0] paddr,
    input wire [31:0] pwdata,
    output reg [31:0] prdata,
    output wire pready,
    output reg pslverr,
    output wire sync_rst_n, irq,
    output reg [5:0] ctrl,
    output reg [31:0] cfg, timeout_reg,
    output reg tx_flush_p, rx_flush_p, err_cnt_clr_p,
    output reg [7:0] err_clr_p,
    output wire tx_wr_en, rx_rd_en,
    input wire [1:0] activity,
    input wire irq_src6,
    input wire tx_empty, tx_full, tx_almost_empty, tx_almost_full,
    input wire rx_empty, rx_full, rx_almost_empty, rx_almost_full,
    input wire [15:0] tx_count, rx_count,
    input wire [7:0] err_status,
    input wire [31:0] err_counts, rx_data
);
    generate
        if (RESET_SYNC_EN != 0) begin : G_RST_SYNC
            do254_rst_sync #(.STAGES(SYNC_STAGES)) u_rst_sync (
                .clk(clk), .async_rst_n(rst_n), .sync_rst_n(sync_rst_n), .rst_busy()
            );
        end else begin : G_DIRECT
            assign sync_rst_n = rst_n;
        end
    endgenerate

    // Unselected slaves cannot stall the shared bus. A held ACCESS commits
    // once on the first rising edge with both PREADY and PENABLE asserted.
    assign pready = !psel || sync_rst_n;
    wire access_ok = psel && penable && pready;
    wire apb_wr = access_ok && pwrite;
    wire [5:0] addr = paddr[7:2];
    assign tx_wr_en = apb_wr && (addr == 6'h08);
    assign rx_rd_en = access_ok && !pwrite && (addr == 6'h09);

    reg [7:0] irq_en;
    wire [7:0] raw = {|err_status, irq_src6, tx_almost_empty,
                      rx_almost_full, rx_full, ~rx_empty, ~tx_full, tx_empty};
    wire [7:0] masked = raw & irq_en;
    assign irq = |masked;

    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            ctrl <= CTRL_RESET;
            cfg <= CFG_RESET;
            timeout_reg <= 0;
            irq_en <= 0;
            tx_flush_p <= 0;
            rx_flush_p <= 0;
            err_cnt_clr_p <= 0;
            err_clr_p <= 0;
        end else begin
            tx_flush_p    <= apb_wr && addr == 6'h01 && pwdata[1];
            rx_flush_p    <= apb_wr && addr == 6'h01 && pwdata[2];
            err_cnt_clr_p <= apb_wr && addr == 6'h01 && pwdata[4];
            err_clr_p     <= (apb_wr && addr == 6'h04) ? pwdata[7:0] : 8'd0;
            if (apb_wr) begin
                case (addr)
                    6'h01: ctrl <= pwdata[5:0] & CTRL_MASK;
                    6'h02: cfg <= pwdata & CFG_MASK;
                    6'h05: irq_en <= pwdata[7:0];
                    6'h0b: timeout_reg <= pwdata;
                    default: ;
                endcase
            end
        end
    end

    always @(*) begin
        prdata = 0;
        pslverr = 0;
        if (psel) begin
            case (addr)
                6'h00: prdata = IP_ID;
                6'h01: prdata = {26'd0, ctrl};
                6'h02: prdata = cfg;
                6'h03: prdata = {8'd0, err_status, 6'd0, rx_almost_empty,
                                rx_almost_full, tx_almost_empty, tx_almost_full,
                                rx_full, rx_empty, tx_full, tx_empty, activity};
                6'h04, 6'h08: prdata = 0;
                6'h05: prdata = {24'd0, irq_en};
                6'h06: prdata = {16'd0, raw, masked};
                6'h07: prdata = {tx_count, rx_count};
                6'h09: prdata = rx_empty ? 32'd0 : rx_data;
                6'h0a: prdata = err_counts;
                6'h0b: prdata = timeout_reg;
                default: pslverr = 1'b1;
            endcase
        end
    end
endmodule
