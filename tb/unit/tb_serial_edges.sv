`timescale 1ns/1ps
// Independent APB and pin-level checks. No DUT internals or UVM required.
module tb_serial_edges;
    reg clk = 0, rst_n = 0;
    always #10 clk = !clk;
    reg psel = 0, penable = 0, pwrite = 0;
    reg [11:0] paddr = 0;
    reg [31:0] pwdata = 0;
    wire [31:0] prdata;
    wire pready, pslverr;
    wire txd, mosi;
    wire [7:0] cs_n;
    wire m_scl, m_sda, s_scl, s_sda;
    wire scl = m_scl & s_scl;
    wire sda = m_sda & s_sda;
    serial_subsys_apb_top #(.SPI_NUM_CS(8)) dut (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable),
        .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .uart_rxd(1'b1), .uart_txd(txd),
        .spi_m_cs_n(cs_n), .spi_m_mosi(mosi), .spi_m_miso(mosi),
        .spi_s_cs_n(1'b1), .spi_s_sclk(1'b0), .spi_s_mosi(1'b0),
        .i2c_m_scl_i(scl), .i2c_m_sda_i(sda),
        .i2c_m_scl_oe_n(m_scl), .i2c_m_sda_oe_n(m_sda),
        .i2c_s_scl_i(scl), .i2c_s_sda_i(sda),
        .i2c_s_scl_oe_n(s_scl), .i2c_s_sda_oe_n(s_sda)
    );
    integer errors = 0;
    reg [31:0] data;

    task automatic access_apb(input bit wr, input [11:0] addr, input [31:0] val);
        @(negedge clk);
        psel = 1; pwrite = wr; paddr = addr; pwdata = val;
        @(negedge clk);
        penable = 1;
        @(posedge clk);
        if (pready !== 1 || pslverr !== 0) $fatal(1, "APB error at %h", addr);
        data = prdata;
        @(negedge clk);
        psel = 0; penable = 0;
    endtask
    task automatic wr(input [11:0] addr, input [31:0] val);
        access_apb(1, addr, val);
    endtask
    task automatic rd(input [11:0] addr);
        access_apb(0, addr, 0);
    endtask
    task automatic reset;
        @(negedge clk);
        rst_n = 0;
        repeat (5) @(negedge clk);
        rst_n = 1;
        repeat (5) @(negedge clk);
    endtask
    initial begin
        repeat (20000) @(posedge clk);
        $fatal(1, "Test timed out");
    end

    integer sel, div;
    reg [7:0] expected;
    reg [31:0] status;
    time last_data_change;
    always @(sda) last_data_change = $time;
    initial begin
        reset();
        wr(12'h104, 1);
        for (sel = 0; sel < 8; sel = sel + 1) begin
            wr(12'h108, (sel << 19) | 5);
            wr(12'h120, 8'h35);
            wait (cs_n != 8'hff);
            @(negedge clk);
            expected = ~(8'b1 << sel);
            $display("SPI sel=%0d cs_n=%02h expected=%02h", sel, cs_n, expected);
            if (cs_n !== expected) errors = errors + 1;
            wait (cs_n == 8'hff);
            repeat (10) @(negedge clk);
        end

        reset();
        wr(12'h120, 8'ha6);  // preload while disabled
        wr(12'h104, 3);      // enable and flush TX in one APB write
        repeat (12) @(negedge clk);
        $display("SPI enable + TX flush: cs_n=%02h expected=ff", cs_n);
        if (cs_n !== 8'hff) errors = errors + 1;
        repeat (200) @(negedge clk);
        rd(12'h11c);
        $display("SPI after flush: tx_count=%0d rx_count=%0d", data[31:16], data[15:0]);
        if (data !== 0) errors = errors + 1;

        // External zero-delay wire, not the internal BIT bypass.
        for (div = 1; div <= 2; div = div + 1) begin
            reset();
            wr(12'h108, div);
            wr(12'h104, 1);
            wr(12'h120, 8'hc6);
            repeat (100) @(negedge clk);
            rd(12'h124);
            $display("SPI pin loop div=%0d: rx=%02h expected=c6", div, data[7:0]);
            if (data !== 32'hc6) errors = errors + 1;
        end

        reset();
        wr(12'h008, 32'h00030001); // 8N1, 32 system clocks per bit
        wr(12'h004, 1);
        wr(12'h020, 8'hff);
        @(negedge txd);
        wr(12'h004, 0);
        repeat (640) @(negedge clk);
        rd(12'h00c);
        // Policy check: either abort to idle or complete the in-flight byte.
        $display("UART disabled for two frames: tx_busy=%b TXD=%b", data[0], txd);
        if (data[0] !== 0 || txd !== 1) errors = errors + 1;

        reset();
        wr(12'h408, 7'h52);
        wr(12'h404, 1);
        wr(12'h308, 12);
        wr(12'h32c, 100);
        wr(12'h304, 32'h21);
        wr(12'h320, 16'h05a4); // START + valid write address, then no next command
        repeat (1000) @(negedge clk);
        rd(12'h30c);
        status = data;
        rd(12'h328);
        $display("I2C one command gap: timeout_count=%0d nack_count=%0d busy=%b bus_active=%b",
                 data[31:16], data[15:0], status[0], status[1]);
        if (data !== 32'h00010000 || status[18] !== 1 || status[1:0] !== 0)
            errors = errors + 1;

        reset();
        wr(12'h408, 7'h52);
        wr(12'h404, 32'h21);  // enable slave clock stretching, TX initially empty
        wr(12'h308, 12);
        wr(12'h304, 32'h21);
        wr(12'h320, 16'h05a5);
        wr(12'h320, 16'h1a00); // READ + NACK + STOP
        wait (s_scl === 0 && m_scl === 1);
        repeat (40) @(negedge clk);
        wr(12'h420, 8'h35);  // bit 7 = 0, SDA must change before SCL rises
        @(posedge scl);
        #0;
        $display("I2C stretch release: first bit SDA=%b, digital setup=%0d ns",
                 sda, $time - last_data_change);
        if (sda !== 0 || last_data_change >= $time) errors = errors + 1;
        repeat (800) @(negedge clk);
        rd(12'h324);
        $display("I2C ideal digital readback=%02h", data[7:0]);
        if (data !== 32'h35) errors = errors + 1;

        if (errors) $fatal(1, "%0d edge checks failed", errors);
        $display("PASS serial edge checks");
        $finish;
    end
endmodule
