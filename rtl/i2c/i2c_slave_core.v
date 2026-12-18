`timescale 1ns/1ps
`include "synth_attrs.vh"
// =============================================================================
// Module  : i2c_slave_core
// Purpose : System-clock-synchronous I2C Slave with 7-bit address (latched at
//           START), synchronized + consensus-filtered inputs, registered FWFT
//           FIFOs, flush-safe TX loading, programmable tSU;DAT stretch-release
//           setup (frequency-independent), and global active-state watchdog.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
module i2c_slave_core #(
    parameter FIFO_ADDR_W   = 4,
    parameter SYNC_STAGES   = 2,
    parameter FILTER_STAGES = 3
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire [6:0]  own_addr,
    input  wire [7:0]  tsu_dat_cycles, // Programmable tSU;DAT before SCL stretch release
    input  wire        stretch_en,
    input  wire [31:0] timeout_cycles, // Active-bus stall watchdog (0 = disabled)

    // FIFO data interface
    input  wire        tx_wr_en,
    input  wire [7:0]  tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Status & single-cycle event pulses
    output wire        busy,
    output wire        tx_full,
    output wire        tx_empty,
    output wire        tx_almost_full,
    output wire        tx_almost_empty,
    output wire        rx_full,
    output wire        rx_empty,
    output wire        rx_almost_full,
    output wire        rx_almost_empty,
    output wire [15:0] tx_count,
    output wire [15:0] rx_count,
    output wire [8:0]  evt_pulse, // [0]done [1]tx_ovf [2]rx_ovf [4]tx_udf [5]timeout [8]fsm_err

    // Split open-drain physical pins
    input  wire        scl_i,
    output wire        scl_o,
    output reg         scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output reg         sda_oe_n
);
    localparam CNT_W = FIFO_ADDR_W + 1;

    localparam [6:0] ST_IDLE     = 7'b000_0001;
    localparam [6:0] ST_ADDR     = 7'b000_0010;
    localparam [6:0] ST_ADDR_ACK = 7'b000_0100;
    localparam [6:0] ST_RX_DATA  = 7'b000_1000;
    localparam [6:0] ST_RX_ACK   = 7'b001_0000;
    localparam [6:0] ST_TX_DATA  = 7'b010_0000;
    localparam [6:0] ST_TX_ACK   = 7'b100_0000;

    assign scl_o = 1'b0;
    assign sda_o = 1'b0;

    wire scl_sync, sda_sync;
    wire scl_f, sda_f;

    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b1)) u_scl_sync (
        .clk(clk), .rst_n(rst_n), .din(scl_i), .dout(scl_sync)
    );
    sync_1bit #(.STAGES(SYNC_STAGES), .RESET_VAL(1'b1)) u_sda_sync (
        .clk(clk), .rst_n(rst_n), .din(sda_i), .dout(sda_sync)
    );
    glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1'b1)) u_scl_flt (
        .clk(clk), .rst_n(rst_n), .din(scl_sync), .dout(scl_f)
    );
    glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1'b1)) u_sda_flt (
        .clk(clk), .rst_n(rst_n), .din(sda_sync), .dout(sda_f)
    );

    reg scl_f_d, sda_f_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            scl_f_d <= 1'b1;
            sda_f_d <= 1'b1;
        end else begin
            scl_f_d <= scl_f;
            sda_f_d <= sda_f;
        end
    end

    wire scl_rise  = ~scl_f_d &  scl_f;
    wire scl_fall  =  scl_f_d & ~scl_f;
    wire start_det =  scl_f & scl_f_d &  sda_f_d & ~sda_f;
    wire stop_det  =  scl_f & scl_f_d & ~sda_f_d &  sda_f;

    // FIFOs
    reg         tx_pop;
    reg         rx_push;
    reg  [7:0]  rx_push_data;

    wire [7:0]       tx_fifo_dout;
    wire             tx_fifo_ovf;
    wire             rx_fifo_ovf;
    wire [CNT_W-1:0] tx_cnt_raw;
    wire [CNT_W-1:0] rx_cnt_raw;

    wire tx_ready = !tx_empty && !tx_fifo_flush && !tx_pop;

    sync_fifo #(
        .DATA_WIDTH (8),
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
        .DATA_WIDTH (8),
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

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    `ATTR_FSM_SAFE
    reg [6:0]  state;
    reg [2:0]  bit_cnt;
    reg [7:0]  shift_reg;
    reg [6:0]  addr_lat;
    reg        rw_dir;
    reg        rx_accepted;
    reg        stretch_wait;
    reg [7:0]  setup_cnt;
    reg        tx_udf_p;
    reg        timeout_p;
    reg        fsm_err_p;

    wire state_valid = (state == ST_IDLE)     || (state == ST_ADDR)    ||
                       (state == ST_ADDR_ACK) || (state == ST_RX_DATA) ||
                       (state == ST_RX_ACK)   || (state == ST_TX_DATA) ||
                       (state == ST_TX_ACK);

    assign busy = (state != ST_IDLE);

    reg busy_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) busy_d <= 1'b0;
        else        busy_d <= busy;
    end
    wire xfer_done_p = busy_d && !busy;

    // Global preloaded 32-bit down-counter watchdog for any active-state stall
    reg  [31:0] wd_cnt;
    wire        wd_active   = en && (state != ST_IDLE) && (timeout_cycles != 32'd0);
    wire        bus_prog    = scl_rise || scl_fall || start_det || stop_det;
    wire        timeout_hit = wd_active && !bus_prog && (wd_cnt <= 32'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wd_cnt <= 32'd0;
        end else if (!wd_active || bus_prog || timeout_hit) begin
            wd_cnt <= timeout_cycles;
        end else begin
            wd_cnt <= wd_cnt - 32'd1;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            bit_cnt      <= 3'd0;
            shift_reg    <= 8'd0;
            addr_lat     <= 7'd0;
            rw_dir       <= 1'b0;
            rx_accepted  <= 1'b0;
            stretch_wait <= 1'b0;
            setup_cnt    <= 8'd0;
            tx_pop       <= 1'b0;
            rx_push      <= 1'b0;
            rx_push_data <= 8'd0;
            scl_oe_n     <= 1'b1;
            sda_oe_n     <= 1'b1;
            tx_udf_p     <= 1'b0;
            timeout_p    <= 1'b0;
            fsm_err_p    <= 1'b0;
        end else begin
            if (rx_push) begin
                rx_accepted <= !rx_full && !rx_fifo_flush;
            end
            tx_pop    <= 1'b0;
            rx_push   <= 1'b0;
            tx_udf_p  <= 1'b0;
            timeout_p <= 1'b0;
            fsm_err_p <= 1'b0;

            if (state_valid && (!en || stop_det || start_det || timeout_hit)) begin
                if (!en || stop_det) begin
                    state        <= ST_IDLE;
                    stretch_wait <= 1'b0;
                    setup_cnt    <= 8'd0;
                    scl_oe_n     <= 1'b1;
                    sda_oe_n     <= 1'b1;
                end else if (start_det) begin
                    state        <= ST_ADDR;
                    bit_cnt      <= 3'd0;
                    addr_lat     <= own_addr;
                    stretch_wait <= 1'b0;
                    setup_cnt    <= 8'd0;
                    scl_oe_n     <= 1'b1;
                    sda_oe_n     <= 1'b1;
                end else begin
                    timeout_p    <= 1'b1;
                    tx_udf_p     <= stretch_wait;
                    state        <= ST_IDLE;
                    stretch_wait <= 1'b0;
                    setup_cnt    <= 8'd0;
                    scl_oe_n     <= 1'b1;
                    sda_oe_n     <= 1'b1;
                end
            end else case (state)
                ST_IDLE: begin
                    scl_oe_n     <= 1'b1;
                    sda_oe_n     <= 1'b1;
                    bit_cnt      <= 3'd0;
                    stretch_wait <= 1'b0;
                    setup_cnt    <= 8'd0;
                end

                ST_ADDR: begin
                    sda_oe_n <= 1'b1;
                    if (scl_rise) begin
                        shift_reg <= {shift_reg[6:0], sda_f};
                        if (bit_cnt == 3'd7) begin
                            bit_cnt <= 3'd0;
                            rw_dir  <= sda_f;
                            state   <= ST_ADDR_ACK;
                        end else begin
                            bit_cnt <= bit_cnt + 3'd1;
                        end
                    end
                end

                ST_ADDR_ACK: begin
                    if (scl_fall) begin
                        if (shift_reg[7:1] == addr_lat) begin
                            if (!sda_oe_n) begin
                                bit_cnt <= 3'd0;
                                if (rw_dir) begin
                                    if (tx_ready) begin
                                        shift_reg <= tx_fifo_dout;
                                        tx_pop    <= 1'b1;
                                        sda_oe_n  <= tx_fifo_dout[7];
                                        state     <= ST_TX_DATA;
                                    end else if (stretch_en) begin
                                        scl_oe_n     <= 1'b0;
                                        sda_oe_n     <= 1'b1;
                                        stretch_wait <= 1'b1;
                                        state        <= ST_TX_DATA;
                                    end else begin
                                        shift_reg <= 8'hFF;
                                        tx_udf_p  <= 1'b1;
                                        sda_oe_n  <= 1'b1;
                                        state     <= ST_TX_DATA;
                                    end
                                end else begin
                                    sda_oe_n <= 1'b1;
                                    state    <= ST_RX_DATA;
                                end
                            end else begin
                                sda_oe_n <= 1'b0; // Drive ACK low
                            end
                        end else begin
                            sda_oe_n <= 1'b1;
                            state    <= ST_IDLE;
                        end
                    end
                end

                ST_RX_DATA: begin
                    sda_oe_n <= 1'b1;
                    if (scl_rise) begin
                        shift_reg <= {shift_reg[6:0], sda_f};
                        if (bit_cnt == 3'd7) begin
                            bit_cnt      <= 3'd0;
                            rx_push      <= 1'b1;
                            rx_push_data <= {shift_reg[6:0], sda_f};
                            state        <= ST_RX_ACK;
                        end else begin
                            bit_cnt <= bit_cnt + 3'd1;
                        end
                    end
                end

                ST_RX_ACK: begin
                    if (scl_fall) begin
                        if (!sda_oe_n) begin
                            sda_oe_n <= 1'b1;
                            bit_cnt  <= 3'd0;
                            state    <= ST_RX_DATA;
                        end else begin
                            sda_oe_n <= !rx_accepted;
                            if (!rx_accepted) begin
                                state <= ST_IDLE;
                            end
                        end
                    end
                end

                ST_TX_DATA: begin
                    if (setup_cnt != 8'd0) begin
                        setup_cnt <= setup_cnt - 8'd1;
                        if (setup_cnt == 8'd1) begin
                            scl_oe_n <= 1'b1; // Release SCL after tSU;DAT
                        end
                    end else if (stretch_wait) begin
                        if (tx_ready) begin
                            shift_reg    <= tx_fifo_dout;
                            tx_pop       <= 1'b1;
                            sda_oe_n     <= tx_fifo_dout[7];
                            stretch_wait <= 1'b0;
                            if (tsu_dat_cycles == 8'd0) begin
                                scl_oe_n <= 1'b1;
                            end else begin
                                setup_cnt <= tsu_dat_cycles;
                            end
                        end
                    end else if (scl_fall) begin
                        if (bit_cnt == 3'd7) begin
                            bit_cnt  <= 3'd0;
                            sda_oe_n <= 1'b1;
                            state    <= ST_TX_ACK;
                        end else begin
                            shift_reg <= {shift_reg[6:0], 1'b0};
                            sda_oe_n  <= shift_reg[6];
                            bit_cnt   <= bit_cnt + 3'd1;
                        end
                    end
                end

                ST_TX_ACK: begin
                    sda_oe_n <= 1'b1;
                    if (scl_rise) begin
                        if (sda_f) begin
                            state <= ST_IDLE; // Master NACK ends burst
                        end
                    end else if (scl_fall) begin
                        bit_cnt <= 3'd0;
                        if (tx_ready) begin
                            shift_reg <= tx_fifo_dout;
                            tx_pop    <= 1'b1;
                            sda_oe_n  <= tx_fifo_dout[7];
                            state     <= ST_TX_DATA;
                        end else if (stretch_en) begin
                            scl_oe_n     <= 1'b0;
                            stretch_wait <= 1'b1;
                            state        <= ST_TX_DATA;
                        end else begin
                            shift_reg <= 8'hFF;
                            tx_udf_p  <= 1'b1;
                            sda_oe_n  <= 1'b1;
                            state     <= ST_TX_DATA;
                        end
                    end
                end

                default: begin
                    fsm_err_p    <= 1'b1;
                    state        <= ST_IDLE;
                    stretch_wait <= 1'b0;
                    setup_cnt    <= 8'd0;
                    scl_oe_n     <= 1'b1;
                    sda_oe_n     <= 1'b1;
                end
            endcase
        end
    end

    assign evt_pulse = {
        fsm_err_p,
        2'b00,
        timeout_p,
        tx_udf_p,
        1'b0,
        rx_fifo_ovf,
        tx_fifo_ovf,
        xfer_done_p
    };

endmodule
