`timescale 1ns/1ps
`include "sizes.vh"
module test_rom;
    reg clk=0, rst=0;
    always #10 clk=~clk;
    edge_top d(clk,rst,1'b1,,);
    integer k,i,total;
    initial begin
        repeat(10) @(negedge clk);
        rst=1;
        repeat(32) @(negedge clk);
        force d.wdata=`TAG;
        force d.wr=1;
        for(k=1;k>=0;k=k-1) begin
            if(k==1) force d.addr=4;
            else force d.addr=0;
            force d.req=1;
            @(negedge clk);
            force d.req=0;
            wait(d.state==4);
            @(negedge clk);
            $display("negative=%d cycles=%d ordinal=%d errors=%d first=%d",k,d.cycles,d.ordinal,d.errors,d.first);
            if(d.cycles!==`CYCLES || d.ordinal!==`CASES || d.errors!==`CASES*k || d.first!==10*k) $fatal;
            total=0;
            for(i=0;i<`CASES;i=i+1) begin
                if(d.stats[i][15:0]!==k) $fatal;
                total=total+d.stats[i][31:16];
            end
            if(total!==`CYCLES) $fatal;
        end
        $display("PASS ROM");
        $finish;
    end
    initial #400000000 $fatal;
endmodule
