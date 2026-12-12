`timescale 1ns/1ps
`include "sizes.vh"
// Reproduce the UVM port trace on the actual DUTs at one sample per clock.
// The optional negative control flips one *expected* bit in each case.
module edge_top(input wire sys_clk,sys_rst_n,uart_rxd,output wire uart_txd,output wire [3:0] led);
 wire clk=sys_clk;
 wire rst_n,req,wr;
 wire [15:0] addr;
 wire [31:0] wdata;
 reg [31:0] reply;
 reg ack,err;
 demo_reset sync_reset(clk,sys_rst_n,rst_n);
 demo_bridge #(.ID(`ID)) bridge(.clk(clk),.rst_n(rst_n),.rx(uart_rxd),.tx(uart_txd),
    .req(req),.wr(wr),.addr(addr),.wdata(wdata),.done(ack),.error(err),.rdata(reply));
 (* rom_style="block" *) reg [12:0] codes [0:`SLOTS-1];
 (* rom_style="block" *) reg [258:0] dictionary [0:`WORDS-1];
 initial begin
   $readmemh("codes.mem",codes);
   $readmemh("dict.mem",dictionary);
 end
 reg [2:0] state;
 reg [15:0] index;
 reg [12:0] code;
 reg [258:0] sample;
 reg [15:0] age;
 reg inject;
 reg [31:0] cycles,errors,first;
 reg [8:0] ordinal;
 reg [15:0] clocks_in_case,bad_in_case;
 reg [31:0] stats [0:`CASES-1];
 wire run=state==3;
 wire end_slot=age==sample[257:242];
 wire advance=state==2 || (run && end_slot);
 wire [95:0] stim=run?sample[241:146]:96'd0;
 wire [145:0] actual;
 trial_device fixture(.clk(clk),.stim(stim),.actual(actual));
 // Only alter the expected copy. The physical DUT stimulus is identical.
 wire flip=inject && clocks_in_case==10;
 wire [145:0] expected=sample[145:0] ^ {145'd0,flip};
 wire mismatch=(actual!=expected);
 wire [15:0] count_next=bad_in_case+mismatch;
 wire [15:0] clocks_next=clocks_in_case+1'b1;
 always @(posedge clk) begin
    if(state==1 || advance) code<=codes[index];
    if(advance) sample<=dictionary[code];
    if(run && end_slot && sample[258]) stats[ordinal]<={clocks_next,count_next};
 end
 assign led={rst_n,run,|errors,state==4};
 always @(posedge clk) begin
   ack<=req;err<=0;
   if(!rst_n) begin
      state<=0;ack<=0;reply<=0;cycles<=0;errors<=0;first<=0;index<=0;age<=0;ordinal<=0;
      inject<=0;clocks_in_case<=0;bad_in_case<=0;
   end else begin
      if(req && wr) begin
         if((addr==0 || addr==4) && wdata==`TAG && (state==0 || state==4)) begin
            state<=1;inject<=addr==4;index<=0;cycles<=0;errors<=0;first<=0;
            ordinal<=0;clocks_in_case<=0;bad_in_case<=0;
         end else err<=1;
      end else if(req) begin
         if(addr>=16'h1000 && addr<16'h1000+4*`CASES && state==4 && addr[1:0]==0) reply<=stats[addr[10:2]];
         else case(addr)
           0:reply<={19'b0,ordinal,inject,state};
           4:reply<=cycles;
           8:reply<=errors;
           12:reply<=first;
           16:reply<=`TAG;
           default:err<=1;
         endcase
      end
      if(state==1) begin index<=1;state<=2;end
      if(advance) begin index<=index+1'b1;age<=0;state<=3;end
      if(run) begin
        cycles<=cycles+1'b1;
        if(!advance) age<=age+1'b1;
        if(mismatch) begin
            if(errors==0)first<=cycles;
            errors<=errors+1'b1;
        end
        clocks_in_case<=clocks_next;
        bad_in_case<=count_next;
        if(end_slot && sample[258]) begin
            clocks_in_case<=0;bad_in_case<=0;
            ordinal<=ordinal+1'b1;
        end
        if(cycles==`CYCLES-1)state<=4;
      end
   end
 end
endmodule
