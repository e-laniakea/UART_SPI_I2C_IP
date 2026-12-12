`timescale 1ns/1ps
// Icarus-only top-level test. No external memory access in this test.
module STARTUPE2(output CFGCLK,CFGMCLK,EOS,PREQ,
    input CLK,GSR,GTS,KEYCLEARB,PACK,USRCCLKO,USRCCLKTS,USRDONEO,USRDONETS);
endmodule
module tb_shared;
    reg clk=0,reset=0,rx=1;
    wire tx;
    tri1 scl,sda;
    always #10 clk=~clk;
    serial_demo dut(.sys_clk(clk),.sys_rst_n(reset),.uart_rxd(rx),.uart_txd(tx),
        .uart2_rxd(1'b1),.flash_miso(1'b1),.iic_scl(scl),.iic_sda(sda));
    localparam T=8680;
    task send;
        input [7:0] data;
        integer j;
        begin
            rx=0;#T;
            for(j=0;j<8;j=j+1)begin rx=data[j];#T;end
            rx=1;#T;
        end
    endtask
    task receive;
        output [7:0] data;
        integer j;
        begin
            @(negedge tx);#(3*T/2);
            for(j=0;j<8;j=j+1)begin data[j]=tx;#T;end
            if(tx!==1) $fatal(1,"Stop bit");
        end
    endtask
    function [7:0] update;
        input [7:0] acc,octet;
        integer j;
        begin
            update=acc^octet;
            for(j=0;j<8;j=j+1) update=(update<<1)^(update[7]?7:0);
        end
    endfunction
    task access;
        input [7:0] opcode;
        input [15:0] addr;
        input [31:0] data;
        input corrupt;
        input [31:0] expected;
        reg [63:0] frame;
        reg [55:0] reply;
        reg [7:0] crc;
        integer i;
        begin
            #20000;
            frame={data,addr,opcode,8'ha5};
            crc=0;
            for(i=0;i<8;i=i+1)begin
                send(frame[8*i+:8]);crc=update(crc,frame[8*i+:8]);
            end
            fork
                send(crc^corrupt);
                begin for(i=0;i<7;i=i+1) receive(reply[8*i+:8]); end
            join
            crc=0;
            for(i=0;i<6;i=i+1) crc=update(crc,reply[8*i+:8]);
            if(reply[55:48]!==crc || reply[15:0]!=={7'd0,corrupt,8'h5a}) $fatal(1,"reply %h",reply);
            if(opcode=="R" && reply[47:16]!==expected) $fatal(1,"read %h got %h",addr,reply);
        end
    endtask
    reg [7:0] raw;
    initial begin
        #500;reset=1;#40000;
        access("R",16'hff00,0,0,32'h53455231);
        access("W",16'hff04,32'h12345678,0,0);
        access("W",16'hff04,32'hbadbad,1,0);
        access("R",16'hff04,0,0,32'h12345678);
        access("W",8,32'h3001a,0,0);
        access("W",32,8'h5a,0,0);
        access("W",16'h1008,1,0,0);
        receive(raw);
        if(raw!==8'h5a) $fatal(1,"IP TX %h",raw);
        #20000;send(8'ha5);
        #101000000;
        access("R",28,0,0,1);
        access("R",36,0,0,8'ha5);
        access("R",16'hff00,0,0,32'h53455231);
        $display("PASS shared UART, CRC rejection, 100 ms timeout and bridge restoration");
        $finish;
    end
    initial #150000000 $fatal(1,"timeout");
endmodule
