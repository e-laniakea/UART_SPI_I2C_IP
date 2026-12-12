`timescale 1ns/1ps
module trial_device(input wire clk,input wire [95:0] stim,output wire [145:0] actual);
    wire rst_n,rxd,sel,enable,wr,txd,irq,ready,error;
    wire [31:0] rd,data;
    wire [7:0] addr;
    assign {rst_n,rxd,sel,enable,wr,addr,data}=stim[44:0];
    uart_apb_top dut(.clk(clk),.rst_n(rst_n),.psel(sel),.penable(enable),.pwrite(wr),
        .paddr(addr),.pwdata(data),.prdata(rd),.pready(ready),.pslverr(error),.rxd(rxd),.txd(txd),.irq(irq));
    assign actual={110'b0,txd,irq,ready,error,(sel && enable && !wr)?rd:32'b0};
endmodule
