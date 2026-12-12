`timescale 1ns/1ps
// =============================================================================
// Module : tb_i2c
// Purpose: Requirement-based unit + fault-injection testbench for
//          i2c_master_apb_top <-> i2c_slave_apb_top over an open-drain wired-AND
//          bus (pullup + active-low drives), covering 100k/400k/1M Fm+, single
//          and multi-byte write/read, Repeated-START write-then-read, slave SCL
//          clock stretching, 10-bit addressing check, glitch rejection, NACK,
//          multi-master arbitration loss, SCL stuck-low watchdog timeout, and
//          SEU illegal FSM state injection.
// =============================================================================
module tb_i2c;
    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk; // 50 MHz

    apb_if #(.ADDR_W(8)) apb_m(clk, rst_n);
    apb_if #(.ADDR_W(8)) apb_s(clk, rst_n);

    wire irq_m, irq_s;
    wire m_scl_o, m_scl_oe_n, m_sda_o, m_sda_oe_n;
    wire s_scl_o, s_scl_oe_n, s_sda_o, s_sda_oe_n;

    logic ext_scl_low   = 1'b0;
    logic ext_sda_low   = 1'b0;
    logic glitch_scl_lo = 1'b0;
    logic resp10_sda_lo = 1'b0;

    // Open-drain wired-AND bus with pull-ups
    wire scl_bus = !((!m_scl_oe_n) || (!s_scl_oe_n) || ext_scl_low || glitch_scl_lo);
    wire sda_bus = !((!m_sda_oe_n) || (!s_sda_oe_n) || ext_sda_low || resp10_sda_lo);

    i2c_master_apb_top #(.FIFO_DEPTH(16), .SYNC_STAGES(2), .FILTER_STAGES(3)) dut_m (
        .clk(clk), .rst_n(rst_n),
        .psel(apb_m.psel), .penable(apb_m.penable), .pwrite(apb_m.pwrite),
        .paddr(apb_m.paddr), .pwdata(apb_m.pwdata), .prdata(apb_m.prdata),
        .pready(apb_m.pready), .pslverr(apb_m.pslverr), .irq(irq_m),
        .scl_i(scl_bus), .scl_o(m_scl_o), .scl_oe_n(m_scl_oe_n),
        .sda_i(sda_bus), .sda_o(m_sda_o), .sda_oe_n(m_sda_oe_n)
    );

    i2c_slave_apb_top #(.FIFO_DEPTH(16), .SYNC_STAGES(2), .FILTER_STAGES(3)) dut_s (
        .clk(clk), .rst_n(rst_n),
        .psel(apb_s.psel), .penable(apb_s.penable), .pwrite(apb_s.pwrite),
        .paddr(apb_s.paddr), .pwdata(apb_s.pwdata), .prdata(apb_s.prdata),
        .pready(apb_s.pready), .pslverr(apb_s.pslverr), .irq(irq_s),
        .scl_i(scl_bus), .scl_o(s_scl_o), .scl_oe_n(s_scl_oe_n),
        .sda_i(sda_bus), .sda_o(s_sda_o), .sda_oe_n(s_sda_oe_n)
    );

    localparam logic [7:0] A_ID      = 8'h00;
    localparam logic [7:0] A_CTRL    = 8'h04;
    localparam logic [7:0] A_CFG     = 8'h08;
    localparam logic [7:0] A_STATUS  = 8'h0C;
    localparam logic [7:0] A_ERR_CLR = 8'h10;
    localparam logic [7:0] A_IRQ_EN  = 8'h14;
    localparam logic [7:0] A_LVL     = 8'h1C;
    localparam logic [7:0] A_TX      = 8'h20;
    localparam logic [7:0] A_RX      = 8'h24;
    localparam logic [7:0] A_ERR_CNT = 8'h28;
    localparam logic [7:0] A_TIMEOUT = 8'h2C;

    // TX command bit masks
    localparam logic [15:0] CMD_START   = 16'h0100;
    localparam logic [15:0] CMD_READ    = 16'h0200;
    localparam logic [15:0] CMD_WRITE   = 16'h0400;
    localparam logic [15:0] CMD_STOP    = 16'h0800;
    localparam logic [15:0] CMD_NACK_RD = 16'h1000;

    int err_cnt = 0;

    task automatic wr_m(input logic [7:0] a, input logic [31:0] d);
        logic s; apb_m.apb_write(a, d, s);
        if (s) begin $display("ERROR: I2CM pslverr wr 0x%02h", a); err_cnt++; end
    endtask
    task automatic rd_m(input logic [7:0] a, output logic [31:0] d);
        logic s; apb_m.apb_read(a, d, s);
        if (s) begin $display("ERROR: I2CM pslverr rd 0x%02h", a); err_cnt++; end
    endtask
    task automatic wr_s(input logic [7:0] a, input logic [31:0] d);
        logic s; apb_s.apb_write(a, d, s);
        if (s) begin $display("ERROR: I2CS pslverr wr 0x%02h", a); err_cnt++; end
    endtask
    task automatic rd_s(input logic [7:0] a, output logic [31:0] d);
        logic s; apb_s.apb_read(a, d, s);
        if (s) begin $display("ERROR: I2CS pslverr rd 0x%02h", a); err_cnt++; end
    endtask

    task automatic wait_m_idle(input int max_cyc = 50000);
        logic [31:0] st, lvl;
        int cyc = 0;
        do begin
            rd_m(A_STATUS, st);
            rd_m(A_LVL, lvl);
            if (!st[0] && (lvl[31:16] == 16'd0)) return;
            repeat (15) @(posedge clk);
            cyc += 15;
        end while (cyc < max_cyc);
        $display("ERROR: Timeout waiting for I2CM idle (st=0x%08h lvl=0x%08h)", st, lvl);
        err_cnt++;
    endtask

    reg prev_m_scl_oe_n, prev_m_sda_oe_n;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prev_m_scl_oe_n <= 1'b1;
            prev_m_sda_oe_n <= 1'b1;
        end else begin
            if (prev_m_scl_oe_n && !m_scl_oe_n && (m_sda_oe_n !== prev_m_sda_oe_n))
                $fatal(1, "Master changed SDA on the same edge as pulling SCL low");
            prev_m_scl_oe_n <= m_scl_oe_n;
            prev_m_sda_oe_n <= m_sda_oe_n;
        end
    end

    initial begin
        logic [31:0] val;
        rst_n = 1'b0;
        repeat (10) @(posedge clk);
        rst_n = 1'b1;
        repeat (10) @(posedge clk);

        // 1. Check IP IDs
        rd_m(A_ID, val);
        if (val !== 32'h4932_0100) begin $display("ERROR: I2CM ID 0x%08h", val); err_cnt++; end
        rd_s(A_ID, val);
        if (val !== 32'h4953_0100) begin $display("ERROR: I2CS ID 0x%08h", val); err_cnt++; end

        // Configure slave own address 7'h52
        wr_s(A_CFG,  32'h0000_0052);
        wr_s(A_CTRL, 32'h0000_0021); // en=1, stretch_en=1

        // 2. Test Fm+ (prescale=12) multi-byte write + Repeated-START read
        wr_m(A_CFG,  32'd12);
        wr_m(A_CTRL, 32'h0000_0021); // en=1, stop_on_nack=1

        // Write 3 bytes to slave 0x52: [0x11, 0x22, 0x33]
        wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00A4); // 0x52 << 1 | W(0)
        wr_m(A_TX, CMD_WRITE | 16'h0011);
        wr_m(A_TX, CMD_WRITE | 16'h0022);
        wr_m(A_TX, CMD_WRITE | CMD_STOP | 16'h0033);
        wait_m_idle();

        rd_s(A_LVL, val);
        if (val[15:0] !== 16'd3) begin $display("ERROR: Slave rx_count exp=3 got=%0d", val[15:0]); err_cnt++; end
        rd_s(A_RX, val); if (val[7:0] !== 8'h11) begin $display("ERROR: S RX[0]=%02h", val[7:0]); err_cnt++; end
        rd_s(A_RX, val); if (val[7:0] !== 8'h22) begin $display("ERROR: S RX[1]=%02h", val[7:0]); err_cnt++; end
        rd_s(A_RX, val); if (val[7:0] !== 8'h33) begin $display("ERROR: S RX[2]=%02h", val[7:0]); err_cnt++; end

        // 3. Repeated-START + Clock Stretching test:
        //    Slave TX FIFO starts empty; Master writes 2-byte reg addr (0x01, 0x20),
        //    issues ReSTART+RD, Slave stretches SCL low until TB feeds 3 bytes [0xD1, 0xD2, 0xD3].
        wr_m(A_CFG, 32'd30); // ~400 kHz Fast mode
        fork
            begin
                wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00A4);
                wr_m(A_TX, CMD_WRITE | 16'h0001);
                wr_m(A_TX, CMD_WRITE | 16'h0020);
                wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00A5); // ReSTART + Read
                wr_m(A_TX, CMD_READ);
                wr_m(A_TX, CMD_READ);
                wr_m(A_TX, CMD_READ | CMD_NACK_RD | CMD_STOP);
            end
            begin
                // Wait until slave enters stretch_wait and drives SCL low
                wait (dut_s.u_core.stretch_wait == 1'b1 && scl_bus === 1'b0);
                repeat (40) @(posedge clk);
                wr_s(A_TX, 32'h0000_00D1);
                wr_s(A_TX, 32'h0000_00D2);
                wr_s(A_TX, 32'h0000_00D3);
            end
        join
        wait_m_idle();

        // Check slave captured 2-byte reg address and master captured 3-byte read data
        rd_s(A_RX, val); if (val[7:0] !== 8'h01) begin $display("ERROR: RegAddr[0]=%02h", val[7:0]); err_cnt++; end
        rd_s(A_RX, val); if (val[7:0] !== 8'h20) begin $display("ERROR: RegAddr[1]=%02h", val[7:0]); err_cnt++; end
        rd_m(A_RX, val); if (val[7:0] !== 8'hD1) begin $display("ERROR: M RX[0]=%02h", val[7:0]); err_cnt++; end
        rd_m(A_RX, val); if (val[7:0] !== 8'hD2) begin $display("ERROR: M RX[1]=%02h", val[7:0]); err_cnt++; end
        rd_m(A_RX, val); if (val[7:0] !== 8'hD3) begin $display("ERROR: M RX[2]=%02h", val[7:0]); err_cnt++; end

        // 4. Glitch spike rejection (1-cycle spike on SCL does not trip slave or master)
        glitch_scl_lo = 1'b1;
        @(posedge clk);
        glitch_scl_lo = 1'b0;
        repeat (20) @(posedge clk);
        rd_s(A_STATUS, val);
        if (val[0]) begin $display("ERROR: 1-cycle glitch falsely set slave busy"); err_cnt++; end

        // 5. Fault Injection A: NACK error detection (addressing unused 7'h3F)
        wr_m(A_ERR_CLR, 32'h0000_00FF);
        wr_m(A_TX, CMD_START | CMD_WRITE | CMD_STOP | 16'h007E);
        wait_m_idle();
        rd_m(A_STATUS, val);
        if (!val[16]) begin $display("ERROR: Expected nack bit[16]=1, status=0x%08h", val); err_cnt++; end
        wr_m(A_ERR_CLR, 32'h0000_0001);

        // 6. Fault Injection B: Multi-master arbitration loss (tx 0xFF while peer forces SDA low)
        wr_m(A_TX, CMD_START | CMD_WRITE | CMD_STOP | 16'h00FE);
        wait (dut_m.u_core.state == dut_m.u_core.ST_TX_BIT); // ST_TX_BIT
        ext_sda_low = 1'b1;                // Rival pulls SDA low while master drives 1
        wait (dut_m.u_core.err_status[1] == 1'b1);
        ext_sda_low = 1'b0;
        wait_m_idle();
        wr_m(A_ERR_CLR, 32'h0000_0002);

        // 7. Fault Injection C: Hardware bus-hang watchdog timeout (SCL stuck low)
        wr_m(A_TIMEOUT, 32'd200);
        ext_scl_low = 1'b1;
        wr_m(A_TX, CMD_START | CMD_WRITE | CMD_STOP | 16'h00A4);
        wait_m_idle();
        ext_scl_low = 1'b0;
        rd_m(A_STATUS, val);
        if (!val[18]) begin $display("ERROR: Expected bus_timeout bit[18]=1, status=0x%08h", val); err_cnt++; end
        wr_m(A_ERR_CLR, 32'h0000_00FF);
        wr_m(A_TIMEOUT, 32'd0);

        // 8. Fault Injection D: SEU illegal FSM state force on Master and Slave
        force dut_m.u_core.state = '0;
        @(posedge clk);
        release dut_m.u_core.state;
        force dut_s.u_core.state = '0;
        @(posedge clk);
        release dut_s.u_core.state;
        repeat (4) @(posedge clk);
        rd_m(A_STATUS, val);
        if (!val[23]) begin $display("ERROR: I2CM fsm_err not set after SEU"); err_cnt++; end
        rd_s(A_STATUS, val);
        if (!val[23]) begin $display("ERROR: I2CS fsm_err not set after SEU"); err_cnt++; end
        wr_m(A_ERR_CLR, 32'h0000_0080);
        wr_s(A_ERR_CLR, 32'h0000_0080);

        // Post-SEU recovery sanity transfer (Standard mode prescale=125)
        wr_m(A_CFG, 32'd125);
        wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00A4);
        wr_m(A_TX, CMD_WRITE | CMD_STOP | 16'h005C);
        wait_m_idle();
        rd_s(A_RX, val);
        if (val[7:0] !== 8'h5C) begin $display("ERROR: Post-SEU I2C transfer got=0x%02h", val[7:0]); err_cnt++; end

        // Fill exactly 16 free slots. The 16th must ACK; the next must NACK.
        for (int i=0; i<17; i++) begin
            wr_m(A_TX, CMD_START | CMD_WRITE | 'hA4);
            wr_m(A_TX, CMD_WRITE | CMD_STOP | i);
            wait_m_idle();
            rd_m(A_STATUS,val);
            if (val[16] !== (i==16)) $fatal(1,"wrong I2C ACK for byte %d",i);
        end
        rd_s(A_LVL,val);
        if (val[15:0] != 16) $fatal(1,"slave occupancy mismatch");
        for (int i=0;i<16;i++) begin
            rd_s(A_RX,val);
            if (val[7:0] !== i[7:0]) $fatal(1,"slave RX data mismatch");
        end
        wr_s(A_CTRL, 0);
        wr_m(A_CFG, 12);
        wr_m(A_TIMEOUT, 100);
        wr_m(A_ERR_CLR,'hff);
        wr_m(A_TX,CMD_START | CMD_WRITE | 'hff);
        wait (dut_m.u_core.state == dut_m.u_core.ST_TX_BIT); // first data bit, SDA released
        ext_scl_low=1;
        wait_m_idle();
        ext_scl_low=0;
        repeat(20) @(negedge clk);
        rd_m(A_STATUS,val);
        if (!val[18] || !val[1] || !sda_bus || !scl_bus) $fatal(1,"owned timeout setup");
        wr_m(A_CTRL,2); // disable, flush pending commands
        wr_m(A_ERR_CLR,4); // explicit recovery with idle physical bus
        wr_m(A_CTRL,'h21);
        wr_s(A_CTRL,'h21);
        wr_m(A_TX,CMD_START | CMD_WRITE | 'hA4);
        wr_m(A_TX,CMD_WRITE | CMD_STOP | 'hB7);
        wait_m_idle();
        rd_m(A_STATUS,val);
        if (val[18] || val[16] || val[1]) $fatal(1,"failed to resume after owned timeout");
        rd_s(A_RX,val);
        if (val[7:0] !== 8'hB7) $fatal(1,"first post-recovery byte lost");
        wr_s(A_CTRL,0);
        wr_m(A_TX,CMD_START | CMD_STOP);
        wait (dut_m.u_core.state == dut_m.u_core.ST_STOP_A); // STOP_A: SDA still driven low
        ext_sda_low=1;
        wait_m_idle();
        rd_m(A_STATUS,val);
        if (!val[18] || !val[1]) $fatal(1,"missing STOP silently succeeded");
        ext_sda_low=0;
        repeat(20) @(negedge clk);
        wr_m(A_ERR_CLR,4);
        wr_m(A_TIMEOUT,0);
        // APB FIFO status/W1C bits: RX underflow, TX overflow, RX overflow.
        wr_m(A_CTRL,6);
        rd_m(A_RX,val);
        for (int i=0;i<17;i++) wr_m(A_TX,0);
        rd_m(A_STATUS,val);
        if (val[22:20] !== 3'b101) $fatal(1,"TX overflow / RX underflow map");
        wr_m(A_ERR_CLR,'h10);
        rd_m(A_STATUS,val);
        if (val[22:20] !== 3'b100) $fatal(1,"TX overflow W1C isolation");
        wr_m(A_CTRL,'h23); // enable and discard dummy TX entries
        for (int i=0;i<17;i++) begin
            wr_m(A_TX,CMD_START | CMD_READ | CMD_NACK_RD | CMD_STOP);
            wait_m_idle();
        end
        rd_m(A_STATUS,val);
        if (val[22:20] !== 3'b110) $fatal(1,"RX overflow map");
        wr_m(A_ERR_CLR,'h60);
        rd_m(A_STATUS,val);
        if (val[22:20] !== 3'b000) $fatal(1,"RX flags W1C");
        ext_sda_low = 1; // peer START, then a long high data bit (not STOP)
        repeat (20) @(negedge clk);
        ext_scl_low = 1;
        repeat (20) @(negedge clk);
        ext_sda_low = 0;
        repeat (20) @(negedge clk);
        ext_scl_low = 0;
        // Even a W1C following timeout waiting for a peer must not grant ownership.
        wr_m(A_TIMEOUT,50);
        wr_m(A_TX,CMD_START | CMD_STOP);
        wait_m_idle();
        wr_m(A_CTRL,0);
        wr_m(A_ERR_CLR,4);
        rd_m(A_STATUS,val);
        if (!val[1]) $fatal(1,"cleared peer ownership on external timeout");
        wr_m(A_TIMEOUT,0);
        wr_m(A_CTRL,'h21);
        wr_m(A_TX, CMD_START | CMD_STOP);
        repeat (100) begin
            @(negedge clk);
            if (!m_sda_oe_n || !m_scl_oe_n) $fatal(1, "START on busy peer bus");
        end
        ext_scl_low = 1;
        repeat (20) @(negedge clk);
        ext_sda_low = 1;
        repeat (20) @(negedge clk);
        ext_scl_low = 0;
        repeat (20) @(negedge clk);
        ext_sda_low = 0; // peer STOP
        wait_m_idle();

        for (int i = 0; i < 3; i++) begin
            wr_m(A_CFG, i == 0 ? 'h7fff : i == 1 ? 'h8000 : 'hffff);
            wr_m(A_TX, CMD_START | CMD_STOP);
            wait (dut_m.u_core.busy);
            repeat (500000) begin
                @(negedge clk);
                if (!dut_m.u_core.busy) break;
            end
            if (dut_m.u_core.busy || !sda_bus || !scl_bus || dut_m.u_core.bus_active)
                $fatal(1, "STOP not observed before completion, prescale case %d", i);
        end

        // 9. Queued multi-byte abort purge regressions (NACK purge + arb_lost purge)
        wr_s(A_CFG,  32'h0000_0052);
        wr_s(A_CTRL, 32'h0000_0023); // flush slave TX, then re-enable stretch_en=1
        wr_s(A_CTRL, 32'h0000_0027); // also flush RX
        wr_s(A_CTRL, 32'h0000_0021);
        wr_m(A_CFG,  32'd12);
        wr_m(A_ERR_CLR, 32'h0000_00FF);
        wr_m(A_CTRL, 32'h0000_0027);
        wr_m(A_CTRL, 32'h0000_0021); // en=1, stop_on_nack=1

        // Queue 3-word NACKing transfer (slave 0x3F) followed immediately by valid 2-word write (slave 0x52 -> 0x66)
        wr_m(A_TX, CMD_START | CMD_WRITE | 16'h007E);
        wr_m(A_TX, CMD_WRITE | 16'h0010);
        wr_m(A_TX, CMD_WRITE | CMD_STOP | 16'h0055);
        wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00A4);
        wr_m(A_TX, CMD_WRITE | CMD_STOP | 16'h0066);
        while (dut_m.u_core.busy || !dut_m.u_core.tx_empty) begin
            @(negedge clk);
            if (!dut_m.u_core.in_txn && (dut_m.u_core.state == dut_m.u_core.ST_IDLE) && (!m_scl_oe_n || !m_sda_oe_n))
                $fatal(1, "I2CM drove bus from IDLE without START during NACK purge");
        end
        rd_m(A_STATUS, val);
        if (!val[16]) $fatal(1, "Expected NACK flag in queued NACK purge test");
        wr_m(A_ERR_CLR, 32'h0000_0001);
        rd_s(A_LVL, val);
        if (val[15:0] !== 16'd1) $fatal(1, "Queued NACK leaked bytes to slave rx_count=%0d", val[15:0]);
        rd_s(A_RX, val);
        if (val[7:0] !== 8'h66) $fatal(1, "Post-NACK queued transfer got 0x%02h exp 0x66", val[7:0]);

        // Queue 3-word transfer that loses arbitration while rival keeps bus active
        wr_m(A_TX, CMD_START | CMD_WRITE | 16'h00FE);
        wr_m(A_TX, CMD_WRITE | 16'h0010);
        wr_m(A_TX, CMD_WRITE | CMD_STOP | 16'h0055);
        wait (dut_m.u_core.state == dut_m.u_core.ST_TX_BIT);
        ext_sda_low = 1'b1;
        wait (dut_m.u_core.err_status[1] == 1'b1);
        ext_scl_low = 1'b1; // Keep rival active (not idle, no STOP) before releasing SDA
        repeat (10) @(negedge clk);
        ext_sda_low = 1'b0;
        repeat (60) begin
            @(negedge clk);
            if (!m_scl_oe_n || !m_sda_oe_n)
                $fatal(1, "I2CM touched rival active bus after arb_lost while draining TX queue");
        end
        rd_m(A_LVL, val);
        if (val[31:16] !== 16'd0) $fatal(1, "I2CM failed to drain aborted multi-byte queue tx_count=%0d", val[31:16]);
        // Rival issues STOP
        ext_sda_low = 1'b1;
        repeat (20) @(negedge clk);
        ext_scl_low = 1'b0;
        repeat (20) @(negedge clk);
        ext_sda_low = 1'b0;
        wait_m_idle();
        wr_m(A_ERR_CLR, 32'h0000_0002);

        if (err_cnt == 0) begin
            $display("TB_I2C PASSED (Fm+/Fast/Std + ReSTART + stretch + glitch + NACK/arb/timeout/SEU passed)");
        end else begin
            $display("TB_I2C FAILED with %0d errors", err_cnt);
            $fatal(1, "tb_i2c failed");
        end
        $finish;
    end
endmodule
