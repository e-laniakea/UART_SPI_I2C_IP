 `timescale 1ns/1ps
// Exactly one isolated DUT plus test instruments. No connections to board NVM.
module matrix_top(input wire sys_clk,sys_rst_n,uart_rxd, output wire uart_txd,output wire [3:0] led);
 wire clk=sys_clk;
 wire rst_n,req,wr,done,error,tx,raw,raw_tx;
 wire [15:0] addr;
 wire [31:0] wdata,rdata;
 demo_reset reset_sync(clk,sys_rst_n,rst_n);
 demo_bridge #(.ID(`IMAGE_ID)) bridge(
     .clk(clk),.rst_n(rst_n),.rx(raw?1'b1:uart_rxd),.tx(tx),
     .req(req),.wr(wr),.addr(addr),.wdata(wdata),.done(done),.error(error),.rdata(rdata));
 assign uart_txd=raw ? raw_tx:tx;
 assign led={rst_n,raw,wr,tx};
 `ifndef EXTERNAL_UART
 assign raw=0;
 assign raw_tx=1;
 `endif
 `ENGINE engine(.clk(clk),.rst_n(rst_n),.req(req),.wr(wr),.addr(addr),.wdata(wdata),
 `ifdef EXTERNAL_UART
   .physical_rx(uart_rxd),.physical_tx(raw_tx),.raw(raw),
 `endif
   .done(done),.error(error),.rdata(rdata));
endmodule
