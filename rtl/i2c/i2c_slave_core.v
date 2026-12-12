`timescale 1ns/1ps
// =============================================================================
// Module : i2c_slave_core
// Purpose: 100% system-clock-synchronous I2C Slave with 7-bit own address,
//          input synchronization + glitch filtering, START/ReSTART/STOP
//          detection, TX/RX FWFT FIFOs, optional SCL clock stretching when TX
//          FIFO is empty on read, hardware timeout recovery, and SEU safe FSM.
// Requirements: REQ-I2CS-001..006
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module i2c_slave_core #(
    parameter integer FIFO_DEPTH    = 16,
    parameter integer SYNC_STAGES   = 2,
    parameter integer FILTER_STAGES = 3
) (
    input  wire        clk,
    input  wire        rst_n,

    // Control & configuration
    input  wire        en,
    input  wire        tx_fifo_flush,
    input  wire        rx_fifo_flush,
    input  wire        err_cnt_clr,
    input  wire [6:0]  own_addr,
    input  wire        stretch_en,
    input  wire [31:0] timeout_cycles,

    // FIFO Data Interface
    input  wire        tx_wr_en,
    input  wire [7:0]  tx_wr_data,
    input  wire        rx_rd_en,
    output wire [7:0]  rx_rd_data,

    // Status & sticky error interface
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
    input  wire [7:0]  err_clr,        // W1C: [0]tx_ovf [1]rx_ovf [2]rx_udf [3]tx_udf [4]bus_timeout [7]fsm
    output reg  [7:0]  err_status,
    output reg  [15:0] tx_udf_cnt,
    output reg  [15:0] timeout_err_cnt,

    // Split open-drain I2C physical pins
    input  wire        scl_i,
    output wire        scl_o,
    output reg         scl_oe_n,
    input  wire        sda_i,
    output wire        sda_o,
    output reg         sda_oe_n
);
    localparam integer CNT_W = $clog2(FIFO_DEPTH + 1);

    localparam [6:0] ST_IDLE        = 7'b0000001;
    localparam [6:0] ST_ADDR        = 7'b0000010;
    localparam [6:0] ST_ADDR_ACK    = 7'b0000100;
    localparam [6:0] ST_RX_DATA     = 7'b0001000;
    localparam [6:0] ST_RX_ACK      = 7'b0010000;
    localparam [6:0] ST_TX_DATA     = 7'b0100000;
    localparam [6:0] ST_TX_ACK      = 7'b1000000;

    assign scl_o = 1'b0;
    assign sda_o = 1'b0;

    wire scl_sync, sda_sync;
    wire scl_f, sda_f;

    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(1)) u_scl_sync (
        .clk(clk), .rst_n(rst_n), .din(scl_i), .dout(scl_sync)
    );
    do254_sync_ff #(.WIDTH(1), .STAGES(SYNC_STAGES), .RESET_VAL(1)) u_sda_sync (
        .clk(clk), .rst_n(rst_n), .din(sda_i), .dout(sda_sync)
    );
    do254_glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1)) u_scl_flt (
        .clk(clk), .rst_n(rst_n), .din(scl_sync), .dout(scl_f)
    );
    do254_glitch_filter #(.STAGES(FILTER_STAGES), .RESET_VAL(1)) u_sda_flt (
        .clk(clk), .rst_n(rst_n), .din(sda_sync), .dout(sda_f)
    );

    reg scl_f_d;
    reg sda_f_d;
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
    wire start_det = scl_f & scl_f_d & sda_f_d & ~sda_f;
    wire stop_det  = scl_f & scl_f_d & ~sda_f_d & sda_f;

    // FIFOs
    reg         tx_pop;
    reg         rx_push;
    reg  [7:0]  rx_push_data;

    wire [7:0]  tx_fifo_dout;
    wire        tx_fifo_ovf;
    wire        rx_fifo_ovf;
    wire        rx_fifo_udf;
    wire [CNT_W-1:0] tx_cnt_raw;
    wire [CNT_W-1:0] rx_cnt_raw;

    do254_sync_fifo #(
        .DATA_WIDTH (8),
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
        .DATA_WIDTH (8),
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

    assign tx_count = {{(16 - CNT_W){1'b0}}, tx_cnt_raw};
    assign rx_count = {{(16 - CNT_W){1'b0}}, rx_cnt_raw};

    // Explicit distance-two encoding. The default branch flags and recovers.
    (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
    reg [6:0] state;
    reg [2:0]  bit_cnt;
    reg [7:0]  shift_reg;
    reg        rw_dir;
    reg        rx_accepted;
    reg        stretch_wait;
    // Worst-case Standard mode tSU;DAT = 250 ns, rounded up at 50 MHz.
    reg [3:0]  setup_left;
    reg [31:0] wd_cnt;
    reg        tx_udf_p;
    reg        timeout_p;
    reg        fsm_err_p;

    assign busy = (state != ST_IDLE);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            setup_left   <= 0;
            state        <= ST_IDLE;
            bit_cnt      <= 3'd0;
            shift_reg    <= 8'd0;
            rw_dir       <= 1'b0;
            stretch_wait <= 1'b0;
            wd_cnt       <= 32'd0;
            tx_pop       <= 1'b0;
            rx_push      <= 1'b0;
            rx_accepted  <= 1'b0;
            rx_push_data <= 8'd0;
            scl_oe_n     <= 1'b1;
            sda_oe_n     <= 1'b1;
            tx_udf_p     <= 1'b0;
            timeout_p    <= 1'b0;
            fsm_err_p    <= 1'b0;
        end else begin
            // Same edge and conditions as the FIFO write; do not sample full
            // again in the ACK phase (the accepted word may have filled it).
            if (rx_push) rx_accepted <= !rx_full && !rx_fifo_flush;
            tx_pop    <= 1'b0;
            rx_push   <= 1'b0;
            tx_udf_p  <= 1'b0;
            timeout_p <= 1'b0;
            fsm_err_p <= 1'b0;

            if (en && !stop_det && !start_det && setup_left != 0) begin
                setup_left <= setup_left - 1'b1;
                if (setup_left == 1) scl_oe_n <= 1;
            end else if (!en) begin
                setup_left <= 0;
                state        <= ST_IDLE;
                stretch_wait <= 1'b0;
                wd_cnt       <= 32'd0;
                scl_oe_n     <= 1'b1;
                sda_oe_n     <= 1'b1;
            end else if (stop_det) begin
                setup_left <= 0;
                state        <= ST_IDLE;
                stretch_wait <= 1'b0;
                wd_cnt       <= 32'd0;
                scl_oe_n     <= 1'b1;
                sda_oe_n     <= 1'b1;
            end else if (start_det) begin
                setup_left <= 0;
                state        <= ST_ADDR;
                bit_cnt      <= 3'd0;
                stretch_wait <= 1'b0;
                wd_cnt       <= 32'd0;
                scl_oe_n     <= 1'b1;
                sda_oe_n     <= 1'b1;
            end else begin
                case (state)
                    ST_IDLE: begin
                        scl_oe_n     <= 1'b1;
                        sda_oe_n     <= 1'b1;
                        bit_cnt      <= 3'd0;
                        stretch_wait <= 1'b0;
                        wd_cnt       <= 32'd0;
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
                            if (shift_reg[7:1] == own_addr) begin
                                if (!sda_oe_n) begin
                                    // Master just clocked our ACK; now move to data phase
                                    bit_cnt <= 3'd0;
                                    if (rw_dir) begin
                                        // Read from slave: load TX byte or stretch SCL
                                        if (!tx_empty) begin
                                            shift_reg <= tx_fifo_dout;
                                            tx_pop    <= 1'b1;
                                            sda_oe_n  <= tx_fifo_dout[7];
                                            state     <= ST_TX_DATA;
                                        end else if (stretch_en) begin
                                            scl_oe_n     <= 1'b0; // Stretch SCL low until TX populated
                                            sda_oe_n     <= 1'b1;
                                            stretch_wait <= 1'b1;
                                            wd_cnt       <= 32'd0;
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
                                    // Drive ACK low on falling edge of 8th SCL
                                    sda_oe_n <= 1'b0;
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
                                if (!rx_accepted)
                                    state <= ST_IDLE;
                            end
                        end
                    end

                    ST_TX_DATA: begin
                        if (stretch_wait) begin
                            if (!tx_empty) begin
                                shift_reg    <= tx_fifo_dout;
                                tx_pop       <= 1'b1;
                                sda_oe_n     <= tx_fifo_dout[7];
                                setup_left   <= 4'd13; // Data first, then release SCL
                                stretch_wait <= 1'b0;
                                wd_cnt       <= 32'd0;
                            end else if (timeout_cycles != 32'd0) begin
                                if (wd_cnt >= timeout_cycles) begin
                                    timeout_p    <= 1'b1;
                                    tx_udf_p     <= 1'b1;
                                    scl_oe_n     <= 1'b1;
                                    sda_oe_n     <= 1'b1;
                                    stretch_wait <= 1'b0;
                                    state        <= ST_IDLE;
                                end else begin
                                    wd_cnt <= wd_cnt + 32'd1;
                                end
                            end
                        end else if (scl_fall) begin
                            if (bit_cnt == 3'd7) begin
                                bit_cnt  <= 3'd0;
                                sda_oe_n <= 1'b1; // Release SDA for Master ACK/NACK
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
                                // Master sent NACK -> transfer ends at next STOP/ReSTART
                                state <= ST_IDLE;
                            end
                        end else if (scl_fall) begin
                            // Master sent ACK -> load next byte for read burst
                            bit_cnt <= 3'd0;
                            if (!tx_empty) begin
                                shift_reg <= tx_fifo_dout;
                                tx_pop    <= 1'b1;
                                sda_oe_n  <= tx_fifo_dout[7];
                                state     <= ST_TX_DATA;
                            end else if (stretch_en) begin
                                scl_oe_n     <= 1'b0;
                                stretch_wait <= 1'b1;
                                wd_cnt       <= 32'd0;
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
                        state        <= ST_IDLE;
                        bit_cnt      <= 3'd0;
                        stretch_wait <= 1'b0;
                        scl_oe_n     <= 1'b1;
                        sda_oe_n     <= 1'b1;
                        fsm_err_p    <= 1'b1;
                    end
                endcase
            end
        end
    end

    wire [7:0] err_events = {
        fsm_err_p,
        2'b00,
        timeout_p,
        tx_udf_p,
        rx_fifo_udf,
        rx_fifo_ovf,
        tx_fifo_ovf
    };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            err_status      <= 8'd0;
            tx_udf_cnt      <= 16'd0;
            timeout_err_cnt <= 16'd0;
        end else begin
            err_status <= (err_status & ~err_clr) | err_events;
            if (err_cnt_clr) begin
                tx_udf_cnt      <= 16'd0;
                timeout_err_cnt <= 16'd0;
            end else begin
                if (tx_udf_p && (tx_udf_cnt != 16'hFFFF))
                    tx_udf_cnt <= tx_udf_cnt + 16'd1;
                if (timeout_p && (timeout_err_cnt != 16'hFFFF))
                    timeout_err_cnt <= timeout_err_cnt + 16'd1;
            end
        end
    end

endmodule
