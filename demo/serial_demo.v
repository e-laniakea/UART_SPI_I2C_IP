`timescale 1ns/1ps
module serial_demo(
    input wire sys_clk, sys_rst_n, uart_rxd,
    output wire uart_txd, output wire [3:0] led,
    input wire uart2_rxd, output wire uart2_txd,
    inout wire iic_scl,iic_sda,
    output wire flash_cs_n, flash_mosi, input wire flash_miso
);
    wire clk,rst_n,req,wr,done,error;
    wire [15:0] addr;
    wire [31:0] wdata,rdata;
    wire dbg_tx, ip_tx, backend_done, backend_error;
    wire [31:0] backend_data;
    // Writing 1 to 1008 reserves a bounded raw UART window on USB_UART.
    // The normal bridge finishes its 0.61 ms reply first. Only then
    // start the IP via APB. A disconnected host cannot lock out control.
    wire arm = req && wr && addr==16'h1008 && wdata==1;
    reg ack;
    reg [22:0] ticks;
    reg raw, launch;
    always @(posedge clk) begin
        if (!rst_n) begin ticks<=0;raw<=0;launch<=0;ack<=0;end
        else begin
            ack<=arm;
            launch<=0;
            if (arm) ticks<=1;
            else if (ticks!=0) begin
                ticks<=ticks+1'b1;
                if(ticks==75000) raw<=1;
                if(ticks==100000) launch<=1;
                if(ticks==5000000) begin ticks<=0;raw<=0;end
            end
        end
    end
    assign done=ack || backend_done;
    assign error=!ack && backend_error;
    assign rdata=ack ? 32'd0 : backend_data;
    assign uart_txd=raw ? ip_tx : dbg_tx;
    assign uart2_txd=raw ? 1'b1 : ip_tx;
    assign clk=sys_clk;
    demo_reset rw(clk,sys_rst_n,rst_n);
    demo_bridge #(.ID(32'h53455231)) bridge (
        .clk(clk),.rst_n(rst_n),.rx(raw || uart_rxd),.tx(dbg_tx),
        .req(req),.wr(wr),.addr(addr),.wdata(wdata),.done(done),.error(error),.rdata(rdata));
    wire flash_sck;
    STARTUPE2 startup (
        .CFGCLK(),.CFGMCLK(),.EOS(),.PREQ(),.CLK(1'b0),.GSR(1'b0),
        .GTS(1'b0),.KEYCLEARB(1'b1),.PACK(1'b0),.USRCCLKO(flash_sck),
        .USRCCLKTS(1'b0),.USRDONEO(1'b1),.USRDONETS(1'b1));
    serial_backend backend (
        .clk(clk),.rst_n(rst_n),.req((req && !arm) || launch),
        .wr(raw ? 1'b1 : wr),.addr(raw ? 16'h0004 : addr),.wdata(raw ? 32'd1 : wdata),
        .done(backend_done),.rdata(backend_data),.error(backend_error),.led(led),
        .uart_rx(raw ? uart_rxd : uart2_rxd),.uart_tx(ip_tx),.scl(iic_scl),.sda(iic_sda),
        .flash_cs_n(flash_cs_n),.flash_mosi(flash_mosi),.flash_miso(flash_miso),
        .flash_sck(flash_sck));
endmodule
