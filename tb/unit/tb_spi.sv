`timescale 1ns/1ps
// =============================================================================
// Module : tb_spi
// Purpose: Requirement-based unit + fault-injection testbench for
//          spi_master_apb_top <-> spi_slave_apb_top covering REQ-SPIM-001..009
//          and REQ-SPIS-001..006 across all 4 (CPOL, CPHA) modes, MSB/LSB,
//          multi-CS, cs_hold burst, BIT loopback, underrun, premature CS abort,
//          and SEU illegal FSM state injection.
// =============================================================================
module tb_spi;
    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk; // 50 MHz

    apb_if #(.ADDR_W(8)) apb_m(clk, rst_n);
    apb_if #(.ADDR_W(8)) apb_s(clk, rst_n);

    wire       irq_m, irq_s;
    wire       sclk, mosi;
    wire [3:0] cs_n;
    wire       miso_o, miso_oe_n;
    logic      abort_force_cs = 1'b0;
    wire       slave_cs_n = abort_force_cs ? 1'b1 : cs_n[1];
    wire       miso = (!miso_oe_n) ? miso_o : 1'b1;

    spi_master_apb_top #(.DATA_WIDTH(8), .FIFO_DEPTH(16), .NUM_CS(4), .SYNC_STAGES(2)) dut_m (
        .clk(clk), .rst_n(rst_n),
        .psel(apb_m.psel), .penable(apb_m.penable), .pwrite(apb_m.pwrite),
        .paddr(apb_m.paddr), .pwdata(apb_m.pwdata), .prdata(apb_m.prdata),
        .pready(apb_m.pready), .pslverr(apb_m.pslverr), .irq(irq_m),
        .spi_sclk(sclk), .spi_mosi(mosi), .spi_miso(miso), .spi_cs_n(cs_n)
    );

    spi_slave_apb_top #(.DATA_WIDTH(8), .FIFO_DEPTH(16), .SYNC_STAGES(2)) dut_s (
        .clk(clk), .rst_n(rst_n),
        .psel(apb_s.psel), .penable(apb_s.penable), .pwrite(apb_s.pwrite),
        .paddr(apb_s.paddr), .pwdata(apb_s.pwdata), .prdata(apb_s.prdata),
        .pready(apb_s.pready), .pslverr(apb_s.pslverr), .irq(irq_s),
        .spi_cs_n(slave_cs_n), .spi_sclk(sclk), .spi_mosi(mosi),
        .spi_miso_o(miso_o), .spi_miso_oe_n(miso_oe_n)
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

    int err_cnt = 0;

    task automatic wr_m(input logic [7:0] a, input logic [31:0] d);
        logic s; apb_m.apb_write(a, d, s);
        if (s) begin $display("ERROR: SPIM pslverr wr 0x%02h", a); err_cnt++; end
    endtask
    task automatic rd_m(input logic [7:0] a, output logic [31:0] d);
        logic s; apb_m.apb_read(a, d, s);
        if (s) begin $display("ERROR: SPIM pslverr rd 0x%02h", a); err_cnt++; end
    endtask
    task automatic wr_s(input logic [7:0] a, input logic [31:0] d);
        logic s; apb_s.apb_write(a, d, s);
        if (s) begin $display("ERROR: SPIS pslverr wr 0x%02h", a); err_cnt++; end
    endtask
    task automatic rd_s(input logic [7:0] a, output logic [31:0] d);
        logic s; apb_s.apb_read(a, d, s);
        if (s) begin $display("ERROR: SPIS pslverr rd 0x%02h", a); err_cnt++; end
    endtask

    task automatic wait_m_idle();
        logic [31:0] st, lvl;
        int cyc = 0;
        do begin
            rd_m(A_STATUS, st);
            rd_m(A_LVL, lvl);
            if (!st[0] && (lvl[31:16] == 16'd0)) return;
            repeat (10) @(posedge clk);
            cyc += 10;
        end while (cyc < 20000);
        $display("ERROR: Timeout waiting for SPIM idle");
        err_cnt++;
    endtask

    initial begin
        logic [31:0] val;
        rst_n = 1'b0;
        repeat (8) @(posedge clk);
        rst_n = 1'b1;
        repeat (8) @(posedge clk);

        // 1. Check IP IDs
        rd_m(A_ID, val);
        if (val !== 32'h5350_0100) begin $display("ERROR: SPIM ID 0x%08h", val); err_cnt++; end
        rd_s(A_ID, val);
        if (val !== 32'h5353_0100) begin $display("ERROR: SPIS ID 0x%08h", val); err_cnt++; end

        // 2. Internal Master BIT Loopback
        wr_m(A_CFG,  {10'd0, 3'd0, 1'b0, 1'b0, 1'b0, 16'd4});
        wr_m(A_CTRL, 32'h0000_0009); // en=1, loopback=1
        wr_m(A_TX,   32'h0000_00A7);
        wait_m_idle();
        rd_m(A_RX, val);
        if (val[7:0] !== 8'hA7) begin $display("ERROR: SPIM BIT got=0x%02h exp=A7", val[7:0]); err_cnt++; end

        // 2b. Fast sclk_div=1 (f_clk/4) loopback timing & data check (unclamped shift divider)
        wr_m(A_CFG,  {10'd0, 3'd0, 1'b0, 1'b0, 1'b0, 16'd1});
        begin
            int fast_cyc;
            fast_cyc = 0;
            fork
                wr_m(A_TX, 32'h0000_00C6);
                begin
                    wait (dut_m.u_core.busy);
                    while (dut_m.u_core.busy && fast_cyc < 200) begin
                        @(posedge clk);
                        fast_cyc++;
                    end
                end
            join
            wait_m_idle();
            if (fast_cyc >= 60) begin
                $display("ERROR: Fast sclk_div=1 appeared clamped (took %0d clks)", fast_cyc);
                err_cnt++;
            end
        end
        rd_m(A_RX, val);
        if (val[7:0] !== 8'hC6) begin $display("ERROR: SPIM fast BIT got=0x%02h exp=C6", val[7:0]); err_cnt++; end

        // 3. Full-duplex Master <-> Slave across all 4 (CPOL, CPHA) modes and LSB/MSB-first
        for (int lsb = 0; lsb <= 1; lsb++) begin
            for (int mode = 0; mode < 4; mode++) begin
                automatic logic cpol = mode[1];
                automatic logic cpha = mode[0];
                automatic logic [7:0] m_byte = 8'h51 + 8'(mode * 17 + lsb * 5);
                automatic logic [7:0] s_byte = 8'hC3 - 8'(mode * 13 + lsb * 3);
                logic [31:0] rxm, rxs;

                wr_m(A_CTRL, 32'h0000_0006); // flush + disable
                wr_s(A_CTRL, 32'h0000_0006);
                wr_m(A_CFG,  {10'd0, 3'd1, lsb[0], cpha, cpol, 16'd5}); // cs_sel=1
                wr_s(A_CFG,  {13'd0, lsb[0], cpha, cpol, 16'h00FF});
                wr_s(A_CTRL, 32'h0000_0001);
                wr_s(A_TX,   {24'd0, s_byte});
                wr_s(A_TX,   {24'd0, ~s_byte});
                wr_m(A_CTRL, 32'h0000_0001);
                wr_m(A_TX,   {24'd0, m_byte});

                wait_m_idle();
                repeat (10) @(posedge clk);
                rd_m(A_RX, rxm);
                rd_s(A_RX, rxs);
                if (rxm[7:0] !== s_byte || rxs[7:0] !== m_byte) begin
                    $display("ERROR: SPI mode(%0d,%0d) lsb=%0d M_RX=0x%02h(exp 0x%02h) S_RX=0x%02h(exp 0x%02h)",
                             cpol, cpha, lsb, rxm[7:0], s_byte, rxs[7:0], m_byte);
                    err_cnt++;
                end
                rd_s(A_LVL, val);
                if (val[31:16] !== 16'd1) $fatal(1, "Slave consumed unsent word, mode=%d", mode);
                wr_m(A_TX, 32'h3C);
                wait_m_idle();
                repeat (10) @(posedge clk);
                rd_m(A_RX, rxm);
                if (rxm[7:0] !== ~s_byte) $fatal(1, "Second CS lost TX word, mode=%d", mode);
                rd_s(A_STATUS, val);
                if (val[19]) $fatal(1, "Spurious slave TX underrun after last word");
            end
        end

        // 4. cs_hold 6-byte continuous burst across CPHA=0 and CPHA=1 + IRQ check
        for (int burst_mode = 0; burst_mode < 4; burst_mode++) begin
            wr_m(A_CTRL, 32'h0000_0006);
            wr_s(A_CTRL, 32'h0000_0006);
            wr_m(A_CFG,  {10'd0, 3'd1, 1'b0, burst_mode[0], burst_mode[1], 16'd5});
            wr_s(A_CFG,  {13'd0, 1'b0, burst_mode[0], burst_mode[1], 16'h00A5});
            wr_s(A_CTRL, 32'h0000_0001);
            for (int i = 0; i < 6; i++) wr_s(A_TX, 32'h90 + i);
            wr_m(A_IRQ_EN, 32'h0000_0004); // rx_avail
            wr_m(A_CTRL, 32'h0000_0021);   // en=1, cs_hold=1
            for (int i = 0; i < 6; i++) wr_m(A_TX, 32'h10 + i);
            wait_m_idle();
            repeat (10) @(posedge clk);
            if (!irq_m) begin $display("ERROR: Expected SPIM IRQ after burst"); err_cnt++; end
            for (int i = 0; i < 6; i++) begin
                automatic logic [31:0] rm, rs;
                rd_m(A_RX, rm);
                rd_s(A_RX, rs);
                if (rm[7:0] !== (8'h90 + 8'(i)) || rs[7:0] !== (8'h10 + 8'(i))) begin
                    $display("ERROR: Burst(mode=%0d)[%0d] M_RX=0x%02h S_RX=0x%02h", burst_mode, i, rm[7:0], rs[7:0]);
                    err_cnt++;
                end
            end
            wr_m(A_IRQ_EN, 32'd0);
        end

        // 5. Fault Injection A: Slave TX underrun + premature CS_n abort
        wr_s(A_ERR_CLR, 32'h0000_00FF);
        wr_m(A_CTRL, 32'h0000_0001); // cs_hold=0
        wr_m(A_TX, 32'h0000_0077);   // Slave TX FIFO is empty -> slave underrun!
        repeat (45) @(posedge clk);
        abort_force_cs = 1'b1;       // Premature CS_n deassertion mid-transfer
        repeat (12) @(posedge clk);
        abort_force_cs = 1'b0;
        wait_m_idle();
        repeat (10) @(posedge clk);
        rd_s(A_STATUS, val);
        if ((val[20:19] & 2'b11) !== 2'b11) begin
            $display("ERROR: Expected slave tx_underrun & abort flags, status=0x%08h", val);
            err_cnt++;
        end
        wr_s(A_ERR_CLR, 32'h0000_00FF);

        // 6. Fault Injection B: SEU illegal FSM state force on Master and Slave
        force dut_m.u_core.state = 3'd7;
        @(posedge clk);
        release dut_m.u_core.state;
        force dut_s.u_core.state = 2'd3;
        @(posedge clk);
        release dut_s.u_core.state;
        repeat (4) @(posedge clk);
        rd_m(A_STATUS, val);
        if (!val[23]) begin $display("ERROR: SPIM fsm_err not set after SEU"); err_cnt++; end
        rd_s(A_STATUS, val);
        if (!val[23]) begin $display("ERROR: SPIS fsm_err not set after SEU"); err_cnt++; end
        wr_m(A_ERR_CLR, 32'h0000_0080);
        wr_s(A_ERR_CLR, 32'h0000_0080);

        if (err_cnt == 0) begin
            $display("TB_SPI PASSED (all CPOL/CPHA modes + cs_hold + BIT + underrun/abort/SEU tests passed)");
        end else begin
            $display("TB_SPI FAILED with %0d errors", err_cnt);
            $fatal(1, "tb_spi failed");
        end
        $finish;
    end
endmodule
