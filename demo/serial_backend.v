`timescale 1ns / 1ps
// APB address map 0000..0fff is identical to serial_subsys_apb_top.
// 1000[1:0] = {external EEPROM, external flash}; zero selects two
// internal master/slave pairs. Every route write resets the subsystem,
// including its FIFOs, before connecting the requested physical pins.
// 1004[4:0] = current interrupt levels. All accesses are word aligned.
module serial_backend (
    input wire clk, rst_n, req, wr,
    input wire [15:0] addr,
    input wire [31:0] wdata,
    output reg done, output reg [31:0] rdata, output reg error,
    output wire [3:0] led,
    input wire uart_rx, output wire uart_tx,
    inout wire scl, sda,
    output wire flash_cs_n, flash_sck, flash_mosi, input wire flash_miso
);
    reg psel, penable;
    wire pready, pslverr;
    wire [31:0] prdata;
    wire [4:0] irq;
    reg [1:0] route;
    reg [4:0] release_pipe;
    reg [10:0] startup;
    wire ready = release_pipe[4] && startup[10];
    reg spi_ext, i2c_ext;

    // On the physical connectors accept only a 32-bit mode-0 JEDEC ID
    // query and EEPROM current-address reads. Never issue write-enable,
    // program, erase, EEPROM data writes, or stream arbitrary SPI opcodes.
    // Unaligned aliases are rejected before the APB decode.
    wire block_spi = route[0] && (
        (addr == 16'h0104 && wdata != 1 && wdata != 0 && wdata != 22) ||
        (addr == 16'h0108 && wdata != 24 && wdata != 49) ||
        (addr == 16'h0120 && wdata != 32'h9f000000));
    wire block_i2c = route[1] && (
        (addr == 16'h0304 && wdata != 33 && wdata != 0 && wdata != 22) ||
        (addr == 16'h0308 && wdata != 124 && wdata != 249) ||
        (addr == 16'h0320 && wdata != 32'h05a1 &&
                             wdata != 32'h0200 && wdata != 32'h1a00));
    always @(posedge clk) begin
        if (!rst_n) begin
            route <= 0;
            spi_ext <= 0;
            i2c_ext <= 0;
            release_pipe <= 0;
            startup <= 0;
            psel <= 0;
            penable <= 0;
            done <= 0;
            error <= 0;
            rdata <= 0;
        end else begin
            release_pipe <= {release_pipe[3:0],1'b1};
            // Keep chip select and enables isolated while routing changes.
            spi_ext <= ready && route[0];
            i2c_ext <= ready && route[1];
            if (!startup[10]) startup <= startup + 1'b1;
            done <= 0;
            error <= 0;
            if (psel) begin
                penable <= 1;
                if (penable && pready) begin
                    psel <= 0;
                    penable <= 0;
                    done <= 1;
                    error <= pslverr;
                    rdata <= prdata;
                end
            end else if (req) begin
                rdata <= 0;
                if (addr == 16'h1000 && (!wr || wdata <= 3)) begin
                    if (wr) begin
                        release_pipe <= 0;
                        route <= wdata[1:0];
                    end
                    rdata <= {30'd0, route};
                    done <= 1;
                end else if (addr == 16'h1004 && !wr) begin
                    rdata <= {27'd0, irq};
                    done <= 1;
                end else if (!ready || addr[15:12] != 0 || addr[1:0] != 0 ||
                             (wr && (block_spi || block_i2c))) begin
                    done <= 1;
                    error <= 1;
                end else begin
                    psel <= 1;
                end
            end
        end
    end

    wire cs_n, sck, mosi, miso, miso_oe_n;
    wire m_scl_z, m_sda_z, s_scl_z, s_sda_z;
    wire scl_int = m_scl_z && s_scl_z;
    wire sda_int = m_sda_z && s_sda_z;
    assign scl = (i2c_ext && !m_scl_z) ? 1'b0 : 1'bz;
    assign sda = (i2c_ext && !m_sda_z) ? 1'b0 : 1'bz;
    // Supply sixteen training clocks to STARTUPE2 while flash is deselected.
    assign flash_cs_n = !spi_ext || cs_n;
    assign flash_sck = !startup[10] ? startup[5] : spi_ext && sck;
    assign flash_mosi = spi_ext && mosi;
    assign led = {(|irq),route,ready};

    serial_subsys_apb_top #(
        .FIFO_DEPTH(16), .SPI_DATA_WIDTH(32), .SPI_NUM_CS(1)
    ) u_sys (
        .clk(clk), .rst_n(release_pipe[3]),
        .psel(psel), .penable(penable), .pwrite(wr),
        .paddr(addr[11:0]), .pwdata(wdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .irq_vec(irq), .irq_any(),
        .uart_rxd(uart_rx), .uart_txd(uart_tx),
        .spi_m_cs_n(cs_n), .spi_m_sclk(sck), .spi_m_mosi(mosi),
        .spi_m_miso(spi_ext ? flash_miso : (miso_oe_n || miso)),
        .spi_s_cs_n(spi_ext || cs_n), .spi_s_sclk(sck), .spi_s_mosi(mosi),
        .spi_s_miso_o(miso), .spi_s_miso_oe_n(miso_oe_n),
        .i2c_m_scl_i(i2c_ext ? scl : scl_int),
        .i2c_m_sda_i(i2c_ext ? sda : sda_int),
        .i2c_m_scl_o(), .i2c_m_scl_oe_n(m_scl_z),
        .i2c_m_sda_o(), .i2c_m_sda_oe_n(m_sda_z),
        .i2c_s_scl_i(i2c_ext || scl_int), .i2c_s_sda_i(i2c_ext || sda_int),
        .i2c_s_scl_o(), .i2c_s_scl_oe_n(s_scl_z),
        .i2c_s_sda_o(), .i2c_s_sda_oe_n(s_sda_z)
    );
endmodule
