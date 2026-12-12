`timescale 1ns/1ps
// Exercise the legacy core ports and all valid CS counts independently.
module spi_cs_sweep #(parameter integer N = 1) (
    input wire clk, rst_n,
    output reg done
);
    reg wr = 0;
    reg [2:0] sel = 0;
    wire [N-1:0] cs_n;
    wire [7:0] errors;
    wire busy;
    spi_master_core #(.NUM_CS(N)) dut (
        .clk(clk), .rst_n(rst_n), .en(1'b1), .tx_fifo_flush(1'b0), .rx_fifo_flush(1'b0),
        .loopback_en(1'b1), .err_cnt_clr(1'b0), .sclk_div(16'd0), .cpol(1'b0),
        .cpha(1'b0), .lsb_first(1'b0), .cs_hold(1'b0), .cs_sel(sel),
        .tx_wr_en(wr), .tx_wr_data(8'hc6), .rx_rd_en(1'b0), .err_clr(8'd0),
        .spi_miso(1'b0), .spi_cs_n(cs_n), .err_status(errors), .busy(busy),
        .rx_rd_data(), .tx_full(), .tx_empty(), .tx_almost_full(), .tx_almost_empty(),
        .rx_full(), .rx_empty(), .rx_almost_full(), .rx_almost_empty(),
        .tx_count(), .rx_count(), .rx_ovf_cnt(), .spi_sclk(), .spi_mosi()
    );
    integer i;
    reg [N-1:0] expected;
    initial begin
        done = 0;
        wait (rst_n);
        for (i = 0; i < 8; i = i + 1) begin
            @(negedge clk);
            sel = i[2:0];
            wr = 1;
            @(negedge clk);
            wr = 0;
            repeat (2) @(negedge clk);
            expected = {N{1'b1}};
            if (i < N) expected[i] = 0;
            if (cs_n !== expected || busy !== (i < N) || errors !== ((i < N) ? 8'h00 : 8'h40))
                $fatal(1, "NUM_CS=%0d sel=%0d cs=%h busy=%b errors=%h", N, i, cs_n, busy, errors);
            wait (busy == 0);
        end
        done = 1;
    end
endmodule

module tb_uart_spi_limits;
    reg clk = 0, rst_n = 0;
    always #10 clk = ~clk;
    reg psel = 0, penable = 0, pwrite = 0;
    reg [11:0] paddr = 0;
    reg [31:0] pwdata = 0;
    wire [31:0] prdata;
    wire ready, error, txd, sclk, mosi, miso_oe_n;
    wire [4:0] irq;
    wire [2:0] cs_n;
    reg slave_cs = 1, slave_sclk = 0;
    wire #1 miso = mosi;
    serial_subsys_apb_top #(.SPI_NUM_CS(3)) dut (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .pwrite(pwrite),
        .paddr(paddr), .pwdata(pwdata), .prdata(prdata), .pready(ready),
        .pslverr(error), .irq_vec(irq), .irq_any(), .uart_rxd(1'b1), .uart_txd(txd),
        .spi_m_miso(miso), .spi_m_mosi(mosi), .spi_m_sclk(sclk), .spi_m_cs_n(cs_n),
        .spi_s_cs_n(slave_cs), .spi_s_sclk(slave_sclk), .spi_s_mosi(1'b1),
        .spi_s_miso_o(), .spi_s_miso_oe_n(miso_oe_n),
        .i2c_m_scl_i(1'b1), .i2c_m_sda_i(1'b1), .i2c_s_scl_i(1'b1), .i2c_s_sda_i(1'b1),
        .i2c_m_scl_o(), .i2c_m_sda_o(), .i2c_s_scl_o(), .i2c_s_sda_o(),
        .i2c_m_scl_oe_n(), .i2c_m_sda_oe_n(), .i2c_s_scl_oe_n(), .i2c_s_sda_oe_n()
    );

    wire [7:0] sweep_done;
    genvar k;
    generate
        for (k = 0; k < 8; k = k + 1) begin : g_sweep
            spi_cs_sweep #(.N(k+1)) inst (.clk(clk), .rst_n(rst_n), .done(sweep_done[k]));
        end
    endgenerate

    task automatic apb(input bit write_op, input [11:0] addr,
                       input [31:0] value, input [31:0] mask);
        @(negedge clk);
        psel = 1; pwrite = write_op; paddr = addr; pwdata = value;
        @(negedge clk);
        penable = 1;
        @(posedge clk);
        while (ready === 0) @(posedge clk);
        if (ready !== 1 || error !== 0) $fatal(1, "APB error at %h", addr);
        if (!write_op && ((prdata & mask) !== value))
            $fatal(1, "APB %h got=%h mask=%h expected=%h", addr, prdata, mask, value);
        @(negedge clk);
        psel = 0; penable = 0;
    endtask
    task automatic wr(input [11:0] addr, input [31:0] value);
        apb(1, addr, value, 0);
    endtask
    task automatic check(input [11:0] addr, input [31:0] value);
        apb(0, addr, value, 32'hffff_ffff);
    endtask

    time t0;
    integer i;
    reg [9:0] frame;
    initial begin
        repeat (6) @(negedge clk);
        rst_n = 1;
        // Disable in the start bit, sample every bit, then resume the queued frame.
        wr(12'h008, 32'h0003_0000);
        wr(12'h020, 8'ha5);
        wr(12'h020, 8'h69);
        wr(12'h004, 1);
        @(negedge txd);
        fork
            wr(12'h004, 0);
            begin
                frame = {1'b1, 8'ha5, 1'b0};
                repeat (8) @(negedge clk);
                for (i = 0; i < 10; i = i + 1) begin
                    if (txd !== frame[i]) $fatal(1, "Disabled UART changed bit %0d", i);
                    repeat (16) @(negedge clk);
                end
            end
        join
        check(12'h01c, 32'h0001_0000);
        apb(0, 12'h00c, 0, 32'h00ff_0003);
        wr(12'h02c, 16);
        wr(12'h014, 4); // RX available
        wr(12'h004, 9);
        @(posedge irq[0]); t0 = $time;
        wr(12'h014, 8'h40); // RX timeout only
        @(posedge irq[0]);
        if ($time - t0 != 16*20) $fatal(1, "UART timeout interval %0t", $time - t0);
        check(12'h024, 8'h69);
        wr(12'h010, 8'h40);
        repeat (32) @(negedge clk);
        apb(0, 12'h00c, 0, 32'h00ff_0003);
        if (irq[0] !== 0) $fatal(1, "UART timeout did not clear");
        $display("UART disable, queued resume, exact 16-clock idle timeout and W1C passed");

        // Invalid CS cannot drive CS0 or lose a word. Correcting CFG resumes it.
        wr(12'h108, (7 << 19) | 1);
        wr(12'h104, 1);
        wr(12'h120, 8'hc6);
        repeat (12) begin
            @(negedge clk);
            if (cs_n !== 3'b111) $fatal(1, "invalid CS selected a device");
        end
        apb(0, 12'h10c, 32'h0040_0000, 32'h00ff_0001);
        check(12'h11c, 32'h0001_0000);
        wr(12'h108, (2 << 19) | 1);
        @(negedge cs_n[2]);
        @(posedge sclk); t0 = $time;
        @(negedge sclk);
        if ($time - t0 != 3*20) $fatal(1, "external divider floor");
        wr(12'h110, 8'h40);
        @(posedge cs_n[2]);
        check(12'h124, 8'hc6);
        apb(0, 12'h10c, 0, 32'h00ff_0001);

        // Budget expires in the current word. Leave no partial RX data.
        wr(12'h12c, 12);
        wr(12'h114, 8'h80);
        wr(12'h120, 8'h92);
        @(negedge cs_n[2]); t0 = $time;
        @(posedge cs_n[2]); #1;
        if ($time - t0 != 12*20+1 || irq[1] !== 1) $fatal(1, "master timeout");
        check(12'h11c, 0);
        apb(0, 12'h10c, 32'h0020_0000, 32'h00ff_0001);
        wr(12'h110, 8'h20);
        wr(12'h12c, 0);
        // Change target during a burst. Complete this word and release the
        // previous CS before transferring the second word under the new CS.
        wr(12'h104, 32'h21);
        wr(12'h120, 8'h35);
        @(negedge cs_n[2]);
        wr(12'h120, 8'hd9);
        wr(12'h108, (1 << 19) | 5);
        @(posedge cs_n[2]); #1;
        if (cs_n !== 3'b111) $fatal(1, "no CS gap");
        @(negedge cs_n[1]); @(posedge cs_n[1]);
        check(12'h124, 8'h35);
        check(12'h124, 8'hd9);
        apb(0, 12'h10c, 0, 32'h00ff_0001);
        $display("SPI master invalid CS, divider floor, timeout, W1C and CS change passed");

        // Interrupted CS with no SCLK must neither consume TX nor restart
        // after W1C while the bus is still selected.
        wr(12'h22c, 12);
        wr(12'h220, 8'h5a);
        wr(12'h204, 1);
        slave_cs = 0;
        @(negedge miso_oe_n); t0 = $time;
        @(posedge miso_oe_n);
        if ($time - t0 != 12*20) $fatal(1, "slave timeout");
        apb(0, 12'h20c, 32'h0020_0000, 32'h00ff_0001);
        wr(12'h210, 8'h20);
        repeat (24) begin
            @(negedge clk);
            if (miso_oe_n !== 1) $fatal(1, "slave restarted while selected");
        end
        check(12'h21c, 32'h0001_0000);
        apb(0, 12'h20c, 0, 32'h00ff_0001);
        slave_cs = 1;
        wr(12'h22c, 0);
        slave_cs = 0;
        @(negedge miso_oe_n);
        repeat (8) begin
            repeat (6) @(negedge clk); slave_sclk = 1;
            repeat (6) @(negedge clk); slave_sclk = 0;
        end
        repeat (6) @(negedge clk);
        if (miso_oe_n !== 0) $fatal(1, "slave did not re-arm");
        #2 slave_cs = 1;
        #1 if (miso_oe_n !== 1) $fatal(1, "late MISO release");
        check(12'h224, 8'hff);
        check(12'h21c, 0);
        apb(0, 12'h20c, 0, 32'h00ff_0001);
        wait (&sweep_done);
        $display("SPI slave timeout, W1C, re-arm, MISO release and 64 CS combinations passed");
        $display("TB_UART_SPI_LIMITS PASSED");
        $finish;
    end

    initial begin
        repeat (5000) @(posedge clk);
        $fatal(1, "UART/SPI limits watchdog");
    end
endmodule
