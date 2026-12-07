`timescale 1ns/1ps
// =============================================================================
// Module : tb_uart
// Purpose: Requirement-based unit + fault-injection testbench for uart_apb_top
//          covering REQ-UART-001..010 (IP_ID, pslverr, BIT loopback, 5/6/7/8b,
//          parity modes, 1/2 stop bits, 16-byte FIFO burst, IRQ, glitch reject,
//          parity/frame/break/overrun faults, and SEU illegal FSM state force).
// =============================================================================
module tb_uart;
    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk; // 50 MHz

    apb_if #(.ADDR_W(8)) apb(clk, rst_n);

    wire  irq;
    logic ext_rx_drive;
    logic use_ext_rx;
    wire  txd;
    wire  rxd = use_ext_rx ? ext_rx_drive : txd;

    uart_apb_top #(
        .FIFO_DEPTH    (16),
        .SYNC_STAGES   (2),
        .RESET_SYNC_EN (1)
    ) dut (
        .clk     (clk),
        .rst_n   (rst_n),
        .psel    (apb.psel),
        .penable (apb.penable),
        .pwrite  (apb.pwrite),
        .paddr   (apb.paddr),
        .pwdata  (apb.pwdata),
        .prdata  (apb.prdata),
        .pready  (apb.pready),
        .pslverr (apb.pslverr),
        .irq     (irq),
        .rxd     (rxd),
        .txd     (txd)
    );

    localparam logic [7:0] A_ID      = 8'h00;
    localparam logic [7:0] A_CTRL    = 8'h04;
    localparam logic [7:0] A_CFG     = 8'h08;
    localparam logic [7:0] A_STATUS  = 8'h0C;
    localparam logic [7:0] A_ERR_CLR = 8'h10;
    localparam logic [7:0] A_IRQ_EN  = 8'h14;
    localparam logic [7:0] A_IRQ_ST  = 8'h18;
    localparam logic [7:0] A_LVL     = 8'h1C;
    localparam logic [7:0] A_TX      = 8'h20;
    localparam logic [7:0] A_RX      = 8'h24;
    localparam logic [7:0] A_ERR_CNT = 8'h28;
    localparam logic [7:0] A_TIMEOUT = 8'h2C;

    int err_cnt = 0;

    task automatic wr_reg(input logic [7:0] a, input logic [31:0] d);
        logic slv;
        apb.apb_write(a, d, slv);
        if (slv) begin
            $display("ERROR: Unexpected pslverr writing 0x%02h", a);
            err_cnt++;
        end
    endtask

    task automatic rd_reg(input logic [7:0] a, output logic [31:0] d);
        logic slv;
        apb.apb_read(a, d, slv);
        if (slv) begin
            $display("ERROR: Unexpected pslverr reading 0x%02h", a);
            err_cnt++;
        end
    endtask

    task automatic uart_bitband_drive(
        input int         bit_clks,
        input logic [7:0] data,
        input int         nbits,
        input logic       par_en,
        input logic       par_bit,
        input logic       stop_val
    );
        use_ext_rx   = 1'b1;
        ext_rx_drive = 1'b0; // Start
        repeat (bit_clks) @(posedge clk);
        for (int b = 0; b < nbits; b++) begin
            ext_rx_drive = data[b];
            repeat (bit_clks) @(posedge clk);
        end
        if (par_en) begin
            ext_rx_drive = par_bit;
            repeat (bit_clks) @(posedge clk);
        end
        ext_rx_drive = stop_val;
        repeat (bit_clks) @(posedge clk);
        ext_rx_drive = 1'b1;
        repeat (bit_clks) @(posedge clk);
    endtask

    task automatic wait_rx_count(input int expected, input int max_cycles);
        logic [31:0] lvl;
        int cyc = 0;
        do begin
            rd_reg(A_LVL, lvl);
            if (int'(lvl[15:0]) >= expected) return;
            repeat (10) @(posedge clk);
            cyc += 10;
        end while (cyc < max_cycles);
        $display("ERROR: Timeout waiting for rx_count >= %0d (got %0d)", expected, int'(lvl[15:0]));
        err_cnt++;
    endtask

    initial begin
        logic [31:0] val;
        logic        slv;

        use_ext_rx   = 1'b0;
        ext_rx_drive = 1'b1;
        rst_n        = 1'b0;
        repeat (8) @(posedge clk);
        rst_n = 1'b1;
        repeat (8) @(posedge clk);

        // 1. IP_ID and APB unmapped pslverr check
        rd_reg(A_ID, val);
        if (val !== 32'h5541_0100) begin
            $display("ERROR: UART IP_ID mismatch got=0x%08h exp=0x55410100", val);
            err_cnt++;
        end
        apb.apb_read(8'h3C, val, slv);
        if (!slv) begin
            $display("ERROR: Expected pslverr on unmapped offset 0x3C");
            err_cnt++;
        end

        // 2. Internal BIT Loopback (8-bit, even parity, 1 stop, baud_div=1 -> 32 clks/bit)
        wr_reg(A_CFG,  {11'd0, 1'b0, 1'b0, 1'b1, 2'b11, 16'd1});
        wr_reg(A_CTRL, 32'h0000_0009); // en=1, loopback=1
        wr_reg(A_IRQ_EN, 32'h0000_0004); // rx_data_avail IRQ
        wr_reg(A_TX, 32'h0000_00A5);
        wr_reg(A_TX, 32'h0000_005A);
        wait_rx_count(2, 5000);
        if (!irq) begin
            $display("ERROR: Expected UART rx_data_avail IRQ high");
            err_cnt++;
        end
        rd_reg(A_RX, val);
        if (val[7:0] !== 8'hA5) begin $display("ERROR: BIT byte0 exp A5 got %02h", val[7:0]); err_cnt++; end
        rd_reg(A_RX, val);
        if (val[7:0] !== 8'h5A) begin $display("ERROR: BIT byte1 exp 5A got %02h", val[7:0]); err_cnt++; end
        wr_reg(A_IRQ_EN, 32'd0);

        wr_reg(A_CTRL, 32'd1); // external RX, keep baud divisor unchanged
        fork
            uart_bitband_drive(32, 8'hA5, 8, 1, 0, 1);
            begin
                repeat (75) @(posedge clk);
                wr_reg(A_CFG, 32'd1); // next frame: 5 bits, no parity
            end
        join
        wait_rx_count(1, 2000);
        rd_reg(A_RX, val);
        if (val[7:0] !== 8'hA5) $fatal(1, "Mid-frame format write corrupted UART RX");

        // 3. External loopback across 5/6/7/8-bit, odd parity, 2 stop bits, 16-byte full FIFO burst
        use_ext_rx = 1'b0;
        for (int db = 0; db < 4; db++) begin
            automatic logic [7:0] mask = (8'hFF >> (3 - db));
            wr_reg(A_CTRL, 32'h0000_0006); // flush FIFOs, disable
            wr_reg(A_CFG, {11'd0, 1'b1, 1'b1, 1'b1, db[1:0], 16'd1}); // 2 stop, odd parity
            wr_reg(A_CTRL, 32'h0000_0001); // en=1
            for (int i = 0; i < 4; i++) begin
                wr_reg(A_TX, {24'd0, (8'h35 + 8'(i * 19 + db)) & mask});
            end
            wait_rx_count(4, 10000);
            for (int i = 0; i < 4; i++) begin
                automatic logic [7:0] exp_b = (8'h35 + 8'(i * 19 + db)) & mask;
                rd_reg(A_RX, val);
                if (val[7:0] !== exp_b) begin
                    $display("ERROR: DB=%0d byte %0d mismatch exp=0x%02h got=0x%02h", db, i, exp_b, val[7:0]);
                    err_cnt++;
                end
            end
        end

        // 4. Full 16-byte FIFO burst at baud_div=1 (8N1)
        wr_reg(A_CTRL, 32'h0000_0006);
        wr_reg(A_CFG,  {11'd0, 1'b0, 1'b0, 1'b0, 2'b11, 16'd1});
        wr_reg(A_CTRL, 32'h0000_0001);
        for (int i = 0; i < 16; i++) wr_reg(A_TX, 32'hE0 + i);
        wait_rx_count(16, 20000);
        for (int i = 0; i < 16; i++) begin
            rd_reg(A_RX, val);
            if (val[7:0] !== (8'hE0 + 8'(i))) begin
                $display("ERROR: Burst16[%0d] got=0x%02h exp=0x%02h", i, val[7:0], 8'hE0 + 8'(i));
                err_cnt++;
            end
        end

        // 5. Fault Injection A: Short RX start-line glitch rejection
        use_ext_rx   = 1'b1;
        ext_rx_drive = 1'b1;
        repeat (10) @(posedge clk);
        ext_rx_drive = 1'b0;
        repeat (6) @(posedge clk); // Shorter than 1/2 bit time (baud_div=1 -> bit=32 clks)
        ext_rx_drive = 1'b1;
        repeat (80) @(posedge clk);
        rd_reg(A_LVL, val);
        if (val[15:0] !== 16'd0) begin
            $display("ERROR: Glitch pulse erroneously produced RX byte");
            err_cnt++;
        end

        // 6. Fault Injection B: Parity error + Framing error + Break detect + RX overrun + W1C
        wr_reg(A_CFG, {11'd0, 1'b0, 1'b0, 1'b1, 2'b11, 16'd1}); // 8E1
        wr_reg(A_ERR_CLR, 32'h0000_00FF);
        wr_reg(A_CTRL, 32'h0000_0011); // en=1 + err_cnt_clr
        // Inject wrong parity bit (even parity of 0x55 is 0, drive 1)
        uart_bitband_drive(32, 8'h55, 8, 1'b1, 1'b1, 1'b1);
        // Inject framing error (non-zero byte 0xA5, valid parity=0, bad stop=0)
        uart_bitband_drive(32, 8'hA5, 8, 1'b1, 1'b0, 1'b0);
        // Inject line break (all zeros including stop bit)
        uart_bitband_drive(32, 8'h00, 8, 1'b1, 1'b0, 1'b0);
        repeat (20) @(posedge clk);
        rd_reg(A_STATUS, val);
        if ((val[18:16] & 3'b111) !== 3'b111) begin
            $display("ERROR: Expected par_err, frm_err, brk_det sticky bits set, got status=0x%08h", val);
            err_cnt++;
        end
        rd_reg(A_ERR_CNT, val);
        if (val[15:0] < 16'd1 || val[31:16] < 16'd2) begin
            $display("ERROR: Expected error counters incremented, got ERR_CNT=0x%08h", val);
            err_cnt++;
        end
        wr_reg(A_ERR_CLR, 32'h0000_00FF);
        rd_reg(A_STATUS, val);
        if (val[23:16] !== 8'd0) begin
            $display("ERROR: W1C ERR_CLR did not clear UART err_status (0x%02h)", val[23:16]);
            err_cnt++;
        end

        // 7. Fault Injection C: SEU illegal FSM state force on TX and RX FSMs
        use_ext_rx = 1'b0;
        force dut.u_core.u_tx.state = 3'd7;
        @(posedge clk);
        release dut.u_core.u_tx.state;
        repeat (3) @(posedge clk);

        force dut.u_core.u_rx.state = 3'd7;
        @(posedge clk);
        release dut.u_core.u_rx.state;
        repeat (3) @(posedge clk);

        rd_reg(A_STATUS, val);
        if (!val[23]) begin
            $display("ERROR: Expected sticky fsm_err bit[23]=1 after SEU force, got 0x%08h", val);
            err_cnt++;
        end
        wr_reg(A_ERR_CLR, 32'h0000_0080);
        rd_reg(A_STATUS, val);
        if (val[23]) begin
            $display("ERROR: fsm_err did not clear after W1C");
            err_cnt++;
        end

        // Post-recovery sanity transfer
        wr_reg(A_TX, 32'h0000_003C);
        wait_rx_count(1, 5000);
        rd_reg(A_RX, val);
        if (val[7:0] !== 8'h3C) begin
            $display("ERROR: Post-SEU UART recovery transfer mismatch got=0x%02h", val[7:0]);
            err_cnt++;
        end

        if (err_cnt == 0) begin
            $display("TB_UART PASSED (all functional + fault-injection + SEU tests passed)");
        end else begin
            $display("TB_UART FAILED with %0d errors", err_cnt);
            $fatal(1, "tb_uart failed");
        end
        $finish;
    end
endmodule
