`timescale 1ns/1ps
// Drive the board backend using the local serial_test.py over stdin/stdout.
// Simulated external devices use wire-level timing and no IP hierarchy taps.
module tb_serial_demo;
    reg clk=0, rst_n=0, req=0, wr=0, uart_rx=1;
    reg [15:0] addr=0;
    reg [31:0] wdata=0;
    wire [31:0] rdata;
    wire [3:0] led;
    wire done, error, uart_tx, flash_cs_n, flash_sck, flash_mosi;
    reg flash_miso=1;
    tri1 scl,sda;
    always #10 clk = ~clk;
    serial_backend dut (.*);

    // CS-low must span a 32-bit command and three dummy bytes.
    reg [31:0] rx_spi=0;
    integer nbits=0, reads=0;
    localparam [23:0] JEDEC=24'h20ba18;
    always @(posedge flash_sck) if (!flash_cs_n) begin
        rx_spi = {rx_spi[30:0],flash_mosi};
        nbits=nbits+1;
    end
    always @(negedge flash_sck)
        if (!flash_cs_n && nbits>=8 && nbits<32) flash_miso=JEDEC[31-nbits];
    always @(posedge flash_cs_n) begin
        if (nbits && (nbits!=32 || rx_spi!==32'h9f000000)) $fatal(1,"SPI framing %h",rx_spi);
        if (nbits) reads=reads+1;
        nbits=0;
        flash_miso=1;
    end

    // 0x50 current-address read with a synthetic incrementing data source.
    reg sink=0;
    assign sda=sink ? 1'b0 : 1'bz;
    reg [7:0] ptr=0, hdr=0;
    integer ib,jb,starts=0;
    initial forever begin
        @(negedge sda);
        if(scl===1'b1) begin
            starts=starts+1;
            repeat(8) begin @(posedge scl);hdr={hdr[6:0],sda};end
            if(hdr!==8'ha1) $fatal(1,"unexpected EEPROM address %h",hdr);
            @(negedge scl); #80; sink=1;
            @(negedge scl); #80; sink=0;
            for(ib=0;ib<8;ib=ib+1) begin
                for(jb=7;jb>=0;jb=jb-1) begin
                    sink=!ptr[jb];
                    @(negedge scl); #80;
                end
                ptr=ptr+1'b1;
                sink=0;
                @(posedge scl);
                if(sda!==(ib==7)) $fatal(1,"bad master ACK at %0d",ib);
                @(negedge scl); #80;
            end
            @(posedge sda);
            if(scl!==1) $fatal(1,"missing EEPROM STOP");
        end
    end

    // Independent 115200 baud peer, with a slight offset from the DUT's
    // integer 16x divider. Shift and check all start/stop boundaries.
    reg [7:0] pc_mem[0:511];
    integer head=0,tail=0,bitno;
`ifndef SERIAL_INTERNAL_ONLY
    initial forever begin
        @(negedge uart_tx); #4340;
        if(uart_tx!==0) $fatal(1,"UART false start");
        for(bitno=0;bitno<8;bitno=bitno+1) begin
            #8681; pc_mem[head][bitno]=uart_tx;
        end
        #8681; if(uart_tx!==1) $fatal(1,"UART stop");
        head=head+1;
    end
`endif
    integer op,a,b,k,rc;
    initial begin
        repeat(10) @(negedge clk);
        rst_n=1;
        repeat(1100) @(negedge clk);
        forever begin
            rc=$fscanf(32'h80000000,"%d %x %x",op,a,b);
            if(rc!=3) $finish;
            case(op)
            0,1: begin
                repeat(32) @(negedge clk);
                req=1; wr=op; addr=a; wdata=b;
                @(negedge clk); req=0;
                while(!done) @(negedge clk);
                $display("R %d %08h",error,rdata);
                if(a=='h1c || a=='h11c || a=='h21c || a=='h31c || a=='h41c)
                    repeat(4096) @(negedge clk);
            end
            2: begin
                while(head==tail) @(negedge clk);
                $display("R 0 %02h",pc_mem[tail]);
                tail=tail+1;
            end
            3: begin
                uart_rx=0; #8681;
                for(k=0;k<8;k=k+1) begin uart_rx=b[k]; #8681; end
                uart_rx=1; #8681;
                $display("R 0 0");
            end
            4: begin
                if(reads!=8 || starts!=4 || head!=280 || ptr!=32)
                    $fatal(1,"monitor counts %d %d %d %d",reads,starts,head,ptr);
                $display("R 0 0");
                $finish;
            end
            5: begin
                tail=head;
                $display("R 0 0");
            end
            endcase
            $fflush();
        end
    end
    initial #200000000 $fatal(1,"simulation timeout");
endmodule
