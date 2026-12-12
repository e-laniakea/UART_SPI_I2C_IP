`timescale 1ns/1ps
// Replay the eight-frame rate probe on a real UART core, never using BIT.
// The internal peer schedules RX transitions in ps and presents the level
// the DUT synchronizer would see on each 50 MHz rising edge.
// External mode gives the CH340 direct access to the same pins for a bounded window.
module rate_engine (
 input wire clk,rst_n,req,wr,physical_rx, input wire [15:0] addr, input wire [31:0] wdata,
 output reg done,error,output reg [31:0] rdata, output wire physical_tx,raw);
 localparam IDLE=0, RESET=1, LOAD=2, ARM=3, RUN=4, SETTLE=5, READ=6;
 reg [2:0] state;
 // [31] strict RX, [30:23] 1/256 tick fraction, [22:21] harness flags.
 reg [31:0] cfg;
 wire [7:0] frac=cfg[30:23];
 reg [31:0] bit_ps,delay_ps;
 reg [23:0] timer;
 reg [3:0] idx;
 wire [1:0] fmt=cfg[17:16];
 wire parity=cfg[18], odd=cfg[19], stop2=cfg[20],short_test=cfg[21],external=cfg[22];
 wire [3:0] width=4'd5+fmt;
 wire [3:0] symbols=4'd2+width+parity+stop2;
 wire [3:0] peer_symbols=short_test ? symbols-1'b1 : symbols;
 wire [19:0] clocks=({4'd0,cfg[15:0]}+1'b1)<<4;
 wire en=state==RUN || state==SETTLE || state==READ;
 reg reset_dut;
 wire [7:0] dout,flags;
 wire [15:0] frames,parity_errors,received;
 wire rx_empty,tx_busy,tx_empty,txd;
 reg peer;
 assign raw=external && ((state==ARM && timer>24'd200000) || state==RUN);
 assign physical_tx=txd;
 function [7:0] data;
    input [2:0] ix;
    case(ix)
     0:data=8'h55;1:data=8'haa;2:data=8'h00;3:data=8'hff;
     4:data=8'h7f;5:data=8'h80;6:data=8'hc3;default:data=8'h3c;
    endcase
 endfunction
 uart_core #(.EXTENDED(1)) dut(
    .clk(clk),.rst_n(reset_dut),.en(en),.tx_fifo_flush(1'b0),.rx_fifo_flush(1'b0),
    .loopback_en(1'b0),.err_cnt_clr(1'b0),.baud_div({cfg[31],frac,cfg[15:0]}),.data_bits(fmt),
    .parity_en(parity),.parity_odd(odd),.stop_bits(stop2),.timeout_cycles(32'd0),
    .tx_wr_en(state==LOAD && !short_test),.tx_wr_data(data(idx[2:0])),
    .rx_rd_en(state==READ && !rx_empty),.rx_rd_data(dout),.tx_busy(tx_busy),
    .tx_empty(tx_empty),.rx_count(received),.rx_empty(rx_empty),
    .err_clr(8'd0),.err_status(flags),.frame_err_cnt(frames),.parity_err_cnt(parity_errors),
    .rxd(external?physical_rx:peer),.txd(txd),.rx_busy(),.rx_full(),.rx_almost_full(),
    .rx_almost_empty(),.tx_full(),.tx_almost_full(),.tx_almost_empty(),.tx_count());
 // Peer drives one continuous burst with the fractional remainder carried
 // across byte boundaries. Timing input is independent of the DUT divider.
 reg [3:0] byte_n,bit_n;
 wire [7:0] pbyte=data(byte_n[2:0]);
 wire [7:0] payload_mask=8'hff>>(8-width);
 wire next_symbol=(bit_n==0)?1'b0 :
    (bit_n<=width)?pbyte[bit_n-1'b1]:
    (parity && bit_n==width+1)?((^(pbyte&payload_mask))^odd):1'b1;
 reg [23:0] wait_cycles;
 reg [127:0] rxbytes;
 reg [31:0] result,err_counts;
 reg [15:0] serialno;
 // Independent input timing and switch-window witness.
 (* ASYNC_REG="TRUE" *) reg [1:0] pin_sync;
 reg old_pin;
 reg [7:0] pin_edges;
 reg [23:0] first_edge,last_edge,first5;
 always @(posedge clk) begin
   pin_sync<={pin_sync[0],physical_rx};
   old_pin<=pin_sync[1];
   if(!rst_n || state==LOAD) begin
     first_edge<=0;last_edge<=0;pin_edges<=0;first5<=0;
   end else if(external && state==RUN && pin_sync[1]!=old_pin && (pin_edges!=0 || !pin_sync[1])) begin
     if(pin_edges==0) first_edge<=timer;
     if(pin_edges==5) first5<=timer-first_edge;
     last_edge<=timer;
     if(!(&pin_edges)) pin_edges<=pin_edges+1'b1;
   end
 end
 // Independent bit-boundary predictor. It uses one step per bit,
 // does not observe the DUT tick and is anchored to the first TX edge.
 reg [7:0] bit_phase;
 wire [8:0] bit_sum={1'b0,bit_phase}+{1'b0,frac[3:0],4'b0};
 wire [19:0] bit_cycles=clocks+frac[7:4]+bit_sum[8];
 // Capture the complete TX bitstream. Any transition outside its bit
 // boundary invalidates the capture. The host resamples it at nominal baud.
 reg [103:0] stream;
 reg [6:0] captured;
 reg [19:0] countdown,low_width;
 reg started,first_low,prev,unaligned;
 always @(posedge clk) begin
   if(!rst_n || state==LOAD) begin
     started<=0;first_low<=0;prev<=1;captured<=0;countdown<=0;
     low_width<=0;unaligned<=0;stream<=0;bit_phase<=frac;
   end else if(state==RUN) begin
     prev<=txd;
     if(!started) begin
       if(!txd) begin
          started<=1;first_low<=1;low_width<=1;countdown<=bit_cycles-1;bit_phase<=bit_sum[7:0];
          stream[0]<=txd;captured<=1;
       end
     end else begin
       if(first_low) begin
         if(txd) first_low<=0;
         else low_width<=low_width+1'b1;
       end
       if(countdown==0) begin
         countdown<=bit_cycles-1;bit_phase<=bit_sum[7:0];
         if(captured<{symbols,3'b000}) begin
           stream[captured]<=txd;captured<=captured+1'b1;
         end else if(!txd) unaligned<=1;
       end else begin
         countdown<=countdown-1'b1;
         if(txd!=prev) unaligned<=1;
       end
     end
   end
 end
 always @(posedge clk) begin
   if(!rst_n) begin
     state<=IDLE;reset_dut<=0;timer<=0;cfg<=0;done<=0;error<=0;rdata<=0;result<=0;
     serialno<=0;peer<=1;idx<=0;delay_ps<=0;bit_ps<=0;err_counts<=0;
     rxbytes<=0;byte_n<=0;bit_n<=0;wait_cycles<=0;
   end else begin
     done<=req;error<=0;
     if(req && wr) begin
       if(state!=IDLE) error<=1;
       else case(addr)
        0:cfg<=wdata;
        4:bit_ps<=wdata;
        8:begin
          delay_ps<=wdata;state<=RESET;reset_dut<=0;timer<=0;serialno<=serialno+1'b1;
          rxbytes<=0;result<=0;err_counts<=0;peer<=1;byte_n<=0;bit_n<=0;
        end
        default:error<=1;
       endcase
     end else if(req) case(addr)
       0:rdata<={serialno,15'd0,state!=IDLE};
       4:rdata<=result;
       8:rdata<=err_counts;
       12:rdata<={4'd0,unaligned,captured,low_width};
       16,20,24,28:rdata<=rxbytes[addr[3:2]*32+:32];
       32:rdata<=stream[31:0];
       36:rdata<=stream[63:32];
       40:rdata<=stream[95:64];
       44:rdata<={24'd0,stream[103:96]};
       48:rdata<=cfg;
       52:rdata<={pin_edges,first5};
       56:rdata<={8'd0,last_edge-first_edge};
       60:rdata<={8'd0,first_edge};
       default:error<=1;
     endcase
     case(state)
       RESET:begin
         timer<=timer+1'b1;
         if(timer==4) begin state<=LOAD;reset_dut<=1;idx<=0; end
       end
       LOAD:begin
         idx<=idx+1'b1;
         if(idx==7 || short_test) begin
           state<=external?ARM:RUN;timer<=0;
         end
       end
       ARM:begin
         timer<=timer+1'b1;
         if(timer==24'd2499999) begin state<=RUN;timer<=0; end
       end
       RUN:begin
         timer<=timer+1'b1;
         if(!external && byte_n<8) begin
           if(delay_ps<20000) begin
             peer<=next_symbol;delay_ps<=delay_ps+bit_ps-20000;
             if(bit_n+1'b1==peer_symbols) begin bit_n<=0;byte_n<=byte_n+1'b1; end
             else bit_n<=bit_n+1'b1;
           end else delay_ps<=delay_ps-20000;
         end
         if((external && timer==(cfg[15:0]>1000 ? 24'd6749999 : 24'd2999999)) ||
            (!external && byte_n==8 && delay_ps<20000 && tx_empty && !tx_busy)) begin
           state<=SETTLE;wait_cycles<=external?24'd50:{clocks,4'd0};peer<=1;
         end else if(!external && byte_n==8 && delay_ps>=20000)
           delay_ps<=delay_ps-20000;
         if(&timer) begin state<=IDLE;result<=32'h80000000; end
       end
       SETTLE:begin
         wait_cycles<=wait_cycles-1'b1;
         if(wait_cycles==0) begin
           result<={6'd0,tx_busy,!tx_empty,flags,received};
           err_counts<={parity_errors,frames};state<=READ;idx<=0;
         end
       end
       READ:begin
         if(!rx_empty) begin rxbytes[idx*8+:8]<=dout;idx<=idx+1'b1; end
         else state<=IDLE;
       end
       default:;
     endcase
   end
 end
endmodule
