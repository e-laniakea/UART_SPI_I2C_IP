`timescale 1ns/1ps
// 50 MHz / 434 = 115207 baud. 8N1, one signed-off request at a time.
// RX: A5 R/W addr16-le data32-le CRC8. TX: 5A status data32-le CRC8.
// CRC-8 polynomial 07 init 00, includes the sync byte. No write retries.
module demo_bridge #(parameter [31:0] ID=0, parameter integer DIV=434) (
 input wire clk, rst_n, rx, output wire tx,
 output reg req, wr, output reg [15:0] addr, output reg [31:0] wdata,
 input wire done, error, input wire [31:0] rdata
);
    function [7:0] crc8;
        input [7:0] c, d;
        integer i;
        reg [7:0] v;
        begin
            v = c ^ d;
            for(i=0;i<8;i=i+1) v = {v[6:0],1'b0} ^ (v[7] ? 8'h07 : 8'h00);
            crc8 = v;
        end
    endfunction
    (* ASYNC_REG="TRUE" *) reg [1:0] sync;
    reg [9:0] rc;
    reg [3:0] rb;
    reg [7:0] rxbyte;
    reg valid;
    always @(posedge clk) begin
        if(!rst_n) begin sync<=3;rc<=0;rb<=0;valid<=0;rxbyte<=0;end
        else begin
            sync <= {sync[0],rx};
            valid<=0;
            if(rb==0) begin
                if(!sync[1]) begin rb<=1;rc<=DIV/2-1;end
            end else if(rc!=0) rc<=rc-1'b1;
            else begin
                rc<=DIV-1;
                rb<=rb+1'b1;
                if(rb==1) begin if(sync[1]) rb<=0;end
                else if(rb<10) rxbyte<={sync[1],rxbyte[7:1]};
                else begin rb<=0;valid<=sync[1];end
            end
        end
    end

    reg [3:0] pos;
    reg [7:0] crc, opcode;
    reg [19:0] timer;
    reg waiting;
    reg [31:0] scratch;
    reg [47:0] payload;
    reg [7:0] outcrc;
    reg [3:0] ob;
    reg [2:0] bytes;
    reg [9:0] tc, frame;
    assign tx = frame[0];
    task reply;
        input [7:0] status;
        input [31:0] value;
        begin
            payload<={value,status,8'h5a};
            outcrc<=0;
            bytes<=7;
            waiting<=0;
        end
    endtask
    always @(posedge clk) begin
        if(!rst_n) begin
            req<=0;wr<=0;addr<=0;wdata<=0;opcode<=0;pos<=0;crc<=0;timer<=0;
            waiting<=0;bytes<=0;tc<=0;ob<=0;frame<=10'h3ff;scratch<=0;
            payload<=0;outcrc<=0;
        end else begin
            req<=0;
            if(ob!=0) begin
                if(tc==0) begin
                    ob<=ob-1'b1;
                    frame<={1'b1,frame[9:1]};
                    tc<=DIV-1;
                end else tc<=tc-1'b1;
            end else if(bytes!=0) begin
                frame<={1'b1,(bytes==1 ? outcrc : payload[7:0]),1'b0};
                outcrc<=crc8(outcrc,payload[7:0]);
                payload<={8'h00,payload[47:8]};
                ob<=10;tc<=DIV-1;bytes<=bytes-1'b1;
            end else if(waiting) begin
                timer<=timer+1'b1;
                if(done) reply(error ? 8'd2 : 8'd0,rdata);
                else if(&timer) reply(3,0);
            end else if(valid) begin
                timer<=0;
                if(pos==0) begin
                    if(rxbyte==8'ha5) begin pos<=1;crc<=crc8(0,rxbyte);end
                end else begin
                    crc<=crc8(crc,rxbyte);
                    pos<=pos+1'b1;
                    case(pos)
                    1: begin opcode<=rxbyte;wr<=rxbyte==8'h57;end
                    2: addr[7:0]<=rxbyte;
                    3: addr[15:8]<=rxbyte;
                    4: wdata[7:0]<=rxbyte;
                    5: wdata[15:8]<=rxbyte;
                    6: wdata[23:16]<=rxbyte;
                    7: wdata[31:24]<=rxbyte;
                    8: begin
                        pos<=0;
                        if(crc!=rxbyte || (opcode!=8'h52 && opcode!=8'h57)) reply(1,0);
                        else if(addr==16'hff00 && !wr) reply(0,ID);
                        else if(addr==16'hff04) begin
                            if(wr) scratch<=wdata;
                            reply(0,scratch);
                        end else if(addr[15:8]==8'hff) reply(2,0);
                        else begin req<=1;waiting<=1;end
                    end
                    default: pos<=0;
                    endcase
                end
            end else if(pos!=0) begin
                timer<=timer+1'b1;
                if(&timer) pos<=0;
            end
        end
    end
endmodule

module demo_reset(input wire clk, good, output wire rst_n);
    (* ASYNC_REG="TRUE" *) reg [3:0] pipe=0;
    always @(posedge clk or negedge good)
        if(!good) pipe<=0;
        else pipe<={pipe[2:0],1'b1};
    assign rst_n=pipe[3];
endmodule
