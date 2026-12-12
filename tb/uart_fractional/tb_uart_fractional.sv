// Independent 50 MHz APB stimulus. No internal DUT nets are sampled or forced.
`timescale 1ns/1ps
module tb_uart_fractional;
    reg clk=0, rst_n=0, psel=0, penable=0, pwrite=0, rxd=1;
    reg [7:0] paddr=0;
    reg [31:0] pwdata=0;
    wire [31:0] prdata;
    wire pready, pslverr, irq, txd;
    always #10 clk = ~clk;
    uart_apb_top dut(.*);
    localparam [7:0] CTRL=4, CFG=8, STATUS=12, CLR=16, LEVEL=28, TX=32, RX=36, ERRS=40;
    integer tx_runs=0, tx_bits=0, rx_runs=0;

    task automatic apb(input bit wr, input [7:0] addr,
                       input [31:0] val, input [31:0] mask);
        @(negedge clk);
        psel=1; pwrite=wr; paddr=addr; pwdata=val;
        @(negedge clk); penable=1;
        @(posedge clk);
        if (pready!==1 || pslverr!==0) $fatal(1,"APB handshake addr=%h",addr);
        if (!wr && ((prdata & mask) !== val))
            $fatal(1,"APB addr=%h read=%h expected=%h mask=%h",addr,prdata,val,mask);
        @(negedge clk); penable=0; psel=0;
    endtask
    task automatic write_reg(input [7:0] addr, input [31:0] val);
        apb(1,addr,val,0);
    endtask
    task automatic check(input [7:0] addr, input [31:0] val);
        apb(0,addr,val,'1);
    endtask
    task automatic setup(input [31:0] val);
        write_reg(CTRL,'h16); // disable, flush both FIFOs and clear error counts
        write_reg(CLR,'hff);
        write_reg(CFG,val);
        check(CFG,val);
        check(LEVEL,0);
        check(ERRS,0);
        apb(0,STATUS,0,'hff0003);
    endtask

    // Start + LSB-first 55 + stop alternates on every boundary, including
    // adjacent frames. The first start uses tick #1 after enabling. The
    // ideal absolute schedule is floor(tick_number * (D+1+F/256)).
    task automatic tx_train(input [15:0] d,input [7:0] f,input integer frames);
        integer i,bit_idx,sample,period256,end_cycle;
        setup({3'b0,f,5'b00011,d});
        for (i=0;i<frames;i=i+1) write_reg(TX,'h55);
        check(LEVEL,frames<<16);
        write_reg(CTRL,1);
        @(negedge txd);
        sample=0;
        period256=256*(d+1)+f;
        for (bit_idx=0;bit_idx<frames*10;bit_idx=bit_idx+1) begin
            end_cycle=((16*(bit_idx+1)+1)*period256)/256 - period256/256;
            while(sample<end_cycle) begin
                @(negedge clk);
                if(txd!==bit_idx[0])
                    $fatal(1,"TX D=%0d F=%0d bit=%0d clk=%0d expected=%b got=%b",
                           d,f,bit_idx,sample,bit_idx[0],txd);
                sample=sample+1;
            end
        end
        @(negedge clk);
        if(txd!==1) $fatal(1,"TX not idle");
        check(LEVEL,0);
        apb(0,STATUS,0,'hff0003);
        tx_runs=tx_runs+1;
        tx_bits=tx_bits+frames*10;
    endtask

    // External peer uses delays in ns, independent of DUT enables.
    task automatic send_frame(input [7:0] value, input bit even_parity,
                              input integer stops,input realtime tbit);
        integer k;
        rxd=0; #(tbit);
        for(k=0;k<8;k=k+1) begin rxd=value[k]; #(tbit); end
        if(even_parity) begin rxd=^value; #(tbit); end
        rxd=1; repeat(stops) #(tbit);
    endtask
    task automatic check_rx(input integer rejected);
        apb(0,STATUS,rejected ? 'h20000 : 0,'hff0003);
        check(ERRS,rejected<<16);
        check(LEVEL,3-rejected);
        if(!rejected) check(RX,'h69);
        check(RX,'hc3);
        check(RX,'ha5);
        check(LEVEL,0);
        write_reg(CLR,2);
        apb(0,STATUS,0,'hff0003);
        check(ERRS,rejected<<16); // W1C must not reset the event counter.
        rx_runs=rx_runs+1;
    endtask
    task automatic rx_train(input [15:0] d,input [7:0] f,input bit strict,
                            input bit two,input bit parity,input bit short_stop,
                            input realtime scale,input realtime offset);
        realtime tbit;
        integer stops;
        tbit=(320.0*(d+1)+1.25*f)*scale;
        stops=two ? 2 : 1;
        setup({strict,2'b0,f,two,1'b0,parity,2'b11,d});
        write_reg(CTRL,1);
        #(offset);
        send_frame('h69,parity,short_stop ? 1 : stops,tbit);
        send_frame('hc3,parity,stops,tbit);
        send_frame('ha5,parity,stops,tbit);
        repeat(16) @(negedge clk);
        check_rx(strict && two && short_stop);
    endtask

    // Strict 8N2 is latched when the first start arrives. While that frame
    // is active, program 8E1 for later starts, without changing the divisor.
    // The first frame has only one stop. The next valid 8E1 frame may
    // itself receive a new format write between its start and validation.
    task automatic format_change(input bit change_again);
        setup(32'h80130001);
        write_reg(CTRL,1);
        fork
            begin
                #13;
                send_frame('h69,0,1,640.0);
                send_frame('hc3,1,1,640.0);
                if (change_again) send_frame('ha5,0,2,640.0);
                else send_frame('ha5,1,1,640.0);
            end
            begin
                repeat(80) @(negedge clk);
                write_reg(CFG,32'h00070001);
                check(CFG,32'h00070001);
            end
            begin
                if (change_again) begin
                    // Frame 2 starts at 6413 ns. Write while its start is low.
                    #6513;
                    write_reg(CFG,32'h80130001);
                    check(CFG,32'h80130001);
                end
            end
        join
        repeat(16) @(negedge clk);
        check_rx(1);
    endtask

    integer f,p;
    initial begin
        repeat(5) @(negedge clk); rst_n=1;
        repeat(8) @(negedge clk);
        check(CFG,'h3001a);
        write_reg(CFG,'1);
        check(CFG,32'h9fffffff);
        write_reg(CFG,0);
        check(CFG,0);
        $display("PASS reset, APB mask and readback");
        for(f=0;f<256;f=f+1) tx_train(0,f,4);
        tx_train(1,0,16);
        tx_train(2,101,16);
        tx_train(26,32,16);
        $display("PASS TX trains=%0d bits=%0d all F=0..255 at D=0 plus D=1,2,26",tx_runs,tx_bits);
        for(p=0;p<2;p=p+1) begin
            rx_train(1,0,0,1,p,1,1.0,4.3);   // legacy RX accepts one stop
            rx_train(1,0,1,0,p,1,1.0,4.3);   // bit 31 alone leaves 8x1 valid
            rx_train(1,0,1,1,p,0,1.0,4.3);   // correct strict frames
            rx_train(1,0,1,1,p,1,1.0,4.3);   // missing second stop
            for(f=0;f<256;f=f+1)
                rx_train(0,f,1,1,p,1,1.0,0.4+(f%19));
            for(f=0;f<8;f=f+1) begin
                rx_train(12,144,1,1,p,1,0.98,0.3+33*f);
                rx_train(12,144,1,1,p,1,1.02,0.3+33*f);
            end
        end
        $display("PASS RX trains=%0d strict and compatibility, parity, recovery, W1C, +/-2%%",rx_runs);
        format_change(0);
        format_change(1);
        $display("PASS strict short-stop recovery with 1 and 2 mid-frame format updates");
        $display("PASS tb_uart_fractional");
        $finish;
    end
    initial #60000000 $fatal(1,"APB test watchdog");
endmodule

// Stand-alone extreme divider values avoid spending 10+ million clocks per bit.
// Check the tick position and absence of spurious pulses on every clock.
module tb_baud_max;
    reg clk=0, rst_n=0, en=0;
    reg [23:0] cfg=0;
    wire tick;
    always #10 clk=~clk;
    uart_baud_gen #(.FRACTIONAL(1)) dut(clk,rst_n,en,cfg,tick);
    task automatic verify(input [7:0] frac);
        integer n,t,deadline;
        @(negedge clk);
        en=0; cfg={frac,16'hffff};
        @(negedge clk);
        if(tick!==0) $fatal(1,"Stopped generator produced tick");
        en=1; t=0;
        for(n=1;n<=4;n=n+1) begin
            deadline=n*65536+n*frac/256;
            while(t<deadline) begin
                @(negedge clk); t=t+1;
                if(tick!==(t==deadline))
                    $fatal(1,"D=65535 F=%0d clock=%0d deadline=%0d tick=%b",frac,t,deadline,tick);
            end
        end
        $display("PASS D=65535 F=%0d ticks=4 clocks=%0d",frac,t);
    endtask
    initial begin
        repeat(3) @(negedge clk); rst_n=1;
        verify(0);
        verify(255);
        $display("PASS tb_baud_max");
        $finish;
    end
    initial #15000000 $fatal(1,"divider watchdog");
endmodule
