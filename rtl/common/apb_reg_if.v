`timescale 1ns/1ps
// =============================================================================
// Module  : apb_reg_if
// Purpose : Unified zero-wait, fully-registered APB3 slave register interface.
//           - Captures prdata/pslverr during SETUP (or first post-reset cycle)
//             for zero-wait registered APB3 reads with clean timing closure.
//           - All writes, WO control pulses, and W1C event clears commit on
//             the exact ACCESS clock edge (zero spurious IRQ delay).
//           - Atomic RX_DATA read/underflow tracking (never drops a byte that
//             arrives between SETUP and ACCESS).
// Register Map (word-aligned, 0x00..0x2C):
//   0x00 IP_ID    (RO)  : Core identifier
//   0x04 CTRL     (RW)  : Persistent control bits (masked); WO pulses read 0
//   0x08 CFG      (RW)  : Primary configuration register
//   0x0C STATUS   (RO)  : Live status (busy, aux_busy, FIFO flags)
//   0x10 EVT_STAT (W1C) : [0] done/rx_to, [1] tx_ovf, [2] rx_ovf, [3] rx_udf,
//                         [7:4] protocol-specific sticky error flags,
//                         [8] fsm_err (SEU illegal FSM state detected)
//   0x14 IRQ_EN   (RW)  : 9-bit interrupt enable mask ([8] = fsm_err)
//   0x18 IRQ_STAT (RO)  : {7'd0, irq_raw[8:0], 7'd0, irq_masked[8:0]}
//   0x1C FIFO_LVL (RO)  : {tx_count[15:0], rx_count[15:0]}
//   0x20 TX_DATA  (WO)  : TX FIFO push
//   0x24 RX_DATA  (RO)  : RX FIFO pop
//   0x28 TIMEOUT  (RW)  : 32-bit timeout threshold (0 = disabled)
//   0x2C CFG2     (RW)  : Secondary configuration register (masked)
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module apb_reg_if #(
    parameter [31:0] IP_ID         = 32'h0000_0000,
    parameter [7:0]  CTRL_MASK     = 8'h01,
    parameter [7:0]  CTRL_RESET    = 8'h00,
    parameter [7:0]  CTRL_PLS_MASK = 8'h06,
    parameter [31:0] CFG_MASK      = 32'h0000_0000,
    parameter [31:0] CFG_RESET     = 32'h0000_0000,
    parameter [31:0] CFG2_MASK     = 32'h0000_0000,
    parameter [31:0] CFG2_RESET    = 32'h0000_0000,
    parameter [8:0]  EVT_MASK      = 9'h1FF,
    parameter        SYNC_STAGES   = 2,
    parameter        RESET_SYNC_EN = 1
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

    output wire        sync_rst_n,
    output wire        irq,

    // Control & Config to Core
    output reg  [7:0]  ctrl,
    output wire [7:0]  ctrl_pulse,
    output reg  [31:0] cfg,
    output reg  [31:0] cfg2,
    output reg  [31:0] timeout_reg,

    // FIFO Handshake
    output wire        tx_wr_en,
    output wire        rx_rd_en,

    // Live Status & Events from Core
    input  wire [1:0]  activity,
    input  wire        tx_empty,
    input  wire        tx_full,
    input  wire        tx_almost_empty,
    input  wire        tx_almost_full,
    input  wire        rx_empty,
    input  wire        rx_full,
    input  wire        rx_almost_empty,
    input  wire        rx_almost_full,
    input  wire [15:0] tx_count,
    input  wire [15:0] rx_count,
    input  wire [31:0] rx_data,
    input  wire [8:0]  evt_pulse
);
    localparam [5:0] ADDR_IP_ID    = 6'h00;
    localparam [5:0] ADDR_CTRL     = 6'h01;
    localparam [5:0] ADDR_CFG      = 6'h02;
    localparam [5:0] ADDR_STATUS   = 6'h03;
    localparam [5:0] ADDR_EVT_STAT = 6'h04;
    localparam [5:0] ADDR_IRQ_EN   = 6'h05;
    localparam [5:0] ADDR_IRQ_STAT = 6'h06;
    localparam [5:0] ADDR_FIFO_LVL = 6'h07;
    localparam [5:0] ADDR_TX_DATA  = 6'h08;
    localparam [5:0] ADDR_RX_DATA  = 6'h09;
    localparam [5:0] ADDR_TIMEOUT  = 6'h0A;
    localparam [5:0] ADDR_CFG2     = 6'h0B;

    generate
        if (RESET_SYNC_EN != 0) begin : g_rst_sync
            rst_sync #(.STAGES(SYNC_STAGES)) u_rst_sync (
                .clk         (clk),
                .async_rst_n (rst_n),
                .sync_rst_n  (sync_rst_n)
            );
        end else begin : g_rst_direct
            assign sync_rst_n = rst_n;
        end
    endgenerate

    // Post-reset release flag: guarantees any ACCESS overlapping reset release
    // gets one cycle to latch registered prdata/pslverr before pready asserts.
    reg rst_rel_d;
    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            rst_rel_d <= 1'b0;
        end else begin
            rst_rel_d <= 1'b1;
        end
    end

    wire [5:0] addr      = paddr[7:2];
    assign pready        = !psel || (sync_rst_n && rst_rel_d);
    wire access_ok       = psel && penable && pready;
    wire apb_wr          = access_ok && pwrite;
    wire apb_rd          = access_ok && !pwrite;

    // Registered snapshot of rx_empty at SETUP so RX_DATA pop is atomic
    reg rx_rd_empty_q;

    assign ctrl_pulse = (apb_wr && (addr == ADDR_CTRL)) ? (pwdata[7:0] & CTRL_PLS_MASK) : 8'h00;
    assign tx_wr_en   = apb_wr && (addr == ADDR_TX_DATA);
    assign rx_rd_en   = apb_rd && (addr == ADDR_RX_DATA) && !rx_rd_empty_q;
    wire   rx_udf_evt = apb_rd && (addr == ADDR_RX_DATA) &&  rx_rd_empty_q;

    // Sticky W1C event/error register (same-cycle new event wins over clear)
    reg  [8:0] evt_stat;
    wire [8:0] evt_clr_mask = (apb_wr && (addr == ADDR_EVT_STAT)) ? pwdata[8:0] : 9'h000;
    wire [8:0] evt_in       = ({evt_pulse[8:4], (evt_pulse[3] | rx_udf_evt), evt_pulse[2:0]}) & EVT_MASK;

    // Interrupt generation:
    //   [0] tx_empty (level)       [4] rx_full (level)
    //   [1] tx_almost_empty (lvl)  [5] xfer_done / rx_to (W1C)
    //   [2] rx_not_empty (level)   [6] fifo_err (W1C)
    //   [3] rx_almost_full (lvl)   [7] proto_err (W1C)
    //                              [8] fsm_err (W1C SEU fault)
    reg  [8:0] irq_en;
    wire [8:0] irq_raw = {
        evt_stat[8],
        (|evt_stat[7:4]),
        (|evt_stat[3:1]),
        evt_stat[0],
        rx_full,
        rx_almost_full,
        (~rx_empty),
        tx_almost_empty,
        tx_empty
    };
    wire [8:0] irq_masked = irq_raw & irq_en;
    assign irq            = |irq_masked;

    // Read mux evaluated during SETUP phase and registered into prdata/pslverr
    reg [31:0] rdata_mux;
    reg        err_mux;

    always @(*) begin
        rdata_mux = 32'd0;
        err_mux   = 1'b0;
        case (addr)
            ADDR_IP_ID:    rdata_mux = IP_ID;
            ADDR_CTRL:     rdata_mux = {24'd0, ctrl};
            ADDR_CFG:      rdata_mux = cfg;
            ADDR_STATUS:   rdata_mux = {22'd0, rx_almost_full, rx_almost_empty,
                                        tx_almost_full, tx_almost_empty,
                                        rx_full, rx_empty, tx_full, tx_empty,
                                        activity};
            ADDR_EVT_STAT: rdata_mux = {23'd0, evt_stat};
            ADDR_IRQ_EN:   rdata_mux = {23'd0, irq_en};
            ADDR_IRQ_STAT: rdata_mux = {7'd0, irq_raw, 7'd0, irq_masked};
            ADDR_FIFO_LVL: rdata_mux = {tx_count, rx_count};
            ADDR_TX_DATA:  rdata_mux = 32'd0;
            ADDR_RX_DATA:  rdata_mux = rx_empty ? 32'd0 : rx_data;
            ADDR_TIMEOUT:  rdata_mux = timeout_reg;
            ADDR_CFG2:     rdata_mux = cfg2;
            default:       err_mux   = 1'b1;
        endcase
    end

    wire capture_phase = psel && (!penable || !rst_rel_d);

    always @(posedge clk or negedge sync_rst_n) begin
        if (!sync_rst_n) begin
            ctrl          <= CTRL_RESET;
            cfg           <= CFG_RESET;
            cfg2          <= CFG2_RESET;
            timeout_reg   <= 32'd0;
            irq_en        <= 9'h000;
            evt_stat      <= 9'h000;
            prdata        <= 32'd0;
            pslverr       <= 1'b0;
            rx_rd_empty_q <= 1'b1;
        end else begin
            evt_stat <= (evt_stat & ~evt_clr_mask) | evt_in;

            if (apb_wr) begin
                case (addr)
                    ADDR_CTRL:    ctrl        <= pwdata[7:0] & CTRL_MASK;
                    ADDR_CFG:     cfg         <= pwdata & CFG_MASK;
                    ADDR_IRQ_EN:  irq_en      <= pwdata[8:0];
                    ADDR_TIMEOUT: timeout_reg <= pwdata;
                    ADDR_CFG2:    cfg2        <= pwdata & CFG2_MASK;
                    default: ;
                endcase
            end

            if (capture_phase) begin
                prdata        <= pwrite ? 32'd0 : rdata_mux;
                pslverr       <= err_mux;
                rx_rd_empty_q <= rx_empty;
            end else if (!psel) begin
                pslverr <= 1'b0;
            end
        end
    end

endmodule
