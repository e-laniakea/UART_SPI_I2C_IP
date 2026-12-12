`timescale 1ns/1ps
// Observe SCLK at CS assertion on a queued transfer. No internal DUT signals.
module tb_spi_cpol;
    reg clk=0, rst_n=0;
    always #10 clk=~clk;
    reg sel=0, access=0;
    reg [7:0] addr;
    reg [31:0] data;
    wire ready, error, sclk;
    wire [1:0] cs_n;
    spi_master_apb_top #(.NUM_CS(2)) dut(
        .clk(clk), .rst_n(rst_n), .psel(sel), .penable(access), .pwrite(1'b1),
        .paddr(addr), .pwdata(data), .pready(ready), .pslverr(error),
        .spi_sclk(sclk), .spi_miso(1'b0), .spi_cs_n(cs_n)
    );
    task automatic wr(input [7:0] a,input [31:0] d);
        begin
            @(negedge clk); sel=1; access=0; addr=a; data=d;
            @(negedge clk); access=1;
            @(posedge clk);
            if(ready!==1 || error!==0) $fatal(1,"APB write failed");
            @(negedge clk); sel=0; access=0;
        end
    endtask
    integer ticks=0, last_change, gap, frames, edges, finished;
    reg enabled=0, prev_clk, prev_idle;
    reg [1:0] target;
    reg prev_level, selected_level;
    always @(posedge clk) begin
        #1;
        ticks=ticks+1;
        if(enabled) begin
            if(sclk!==prev_clk) last_change=ticks;
            if(prev_idle && cs_n!=2'b11) begin
                frames=frames+1;
                edges=0;
                if(frames==1 && cs_n!==2'b10) $fatal(1,"first CS");
                if(frames==2) begin
                    gap=ticks-last_change;
                    target=cs_n;
                    prev_level=prev_clk;
                    selected_level=sclk;
                end
            end
            if(!prev_idle && cs_n!=2'b11 && sclk!==prev_clk) edges=edges+1;
            if(!prev_idle && cs_n==2'b11) begin
                if(edges!=16) $fatal(1,"expected 16 in-frame clock edges, got %0d",edges);
                finished=finished+1;
            end
        end
        prev_clk=sclk;
        prev_idle=&cs_n;
    end
    // kind=0 unchanged CPOL, kind=1 change in flight, kind=2 change while idle.
    task automatic probe(input integer kind,input bit pol,input bit pha,input bit cs);
        reg new_pol;
        reg [31:0] cfg;
        begin
            enabled=0; rst_n=0;
            repeat(3) @(negedge clk);
            rst_n=1; repeat(6) @(negedge clk);
            frames=0; finished=0; last_change=ticks; gap=-1; enabled=1;
            new_pol=(kind==0)?pol:!pol;
            cfg=(cs<<19)|(pha<<17)|(new_pol<<16)|5;
            wr(8'h08,(pha<<17)|(pol<<16)|5);
            wr(8'h20,8'h55);
            if(kind!=2) wr(8'h20,8'haa);
            wr(8'h04,1);
            wait(frames==1); repeat(20) @(negedge clk);
            if(kind==2) begin
                wait(finished==1);
                repeat(12) @(negedge clk);
            end
            wr(8'h08,cfg);
            if(kind==2) wr(8'h20,8'haa);
            wait(finished==2); repeat(10) @(negedge clk);
            if(frames!=2 || target!==(cs?2'b01:2'b10) || selected_level!==new_pol)
                $fatal(1,"wrong frame count, CS, or polarity");
            if(kind!=1 && gap<=0) $fatal(1,"control did not settle SCLK");
            $display("SPI kind=%0d old_pol=%0d new_pol=%0d pha=%0d next_cs=%0d prior_sclk=%0d at_cs_sclk=%0d stable_clocks=%0d same_edge=%0d",
                     kind,pol,new_pol,pha,cs,prev_level,selected_level,gap,gap==0);
        end
    endtask
    integer k,p,h,c;
    initial begin
        for(k=0;k<3;k=k+1) for(p=0;p<2;p=p+1)
            for(h=0;h<2;h=h+1) for(c=0;c<2;c=c+1) probe(k,p,h,c);
        $display("DONE SPI");
        $finish;
    end
    initial #1000000 $fatal(1,"timeout");
endmodule
