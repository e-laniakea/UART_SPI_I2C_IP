`timescale 1ns/1ps
// One shared pin-level fixture for the SystemVerilog driver and the FPGA.
// No hierarchical force or sampling of internal DUT state.
module bus_devices(input wire clk, input wire [71:0] stim, output wire [145:0] actual);
    wire i2c=stim[71], rst_n=stim[70];
    wire en,slave_wr;
    wire [15:0] div,cmd[0:1];
    wire [1:0] wr,pop,busy,tx_empty;
    wire [7:0] slave_data,clear,err[0:2],rx[0:1];
    wire [15:0] level[0:1],nacks[0:1],timeouts[0:1];
    wire [2:0] scl_release,sda_release;
    wire scl=&scl_release, sda=&sda_release;
    assign {en,div,wr,pop,cmd[0],cmd[1],slave_wr,slave_data,clear}=stim[69:0];
    genvar i;
    generate for(i=0;i<2;i=i+1) begin: controller
        i2c_master_core dut(
            .clk(clk),.rst_n(i2c && rst_n),.en(en),.tx_fifo_flush(1'b0),.rx_fifo_flush(1'b0),
            .err_cnt_clr(1'b0),.stop_on_nack(1'b1),.prescale(div),.timeout_cycles(32'd10000),
            .tx_wr_en(wr[i]),.tx_wr_data(cmd[i]),.tx_empty(tx_empty[i]),.busy(busy[i]),
            .rx_rd_en(pop[i]),.rx_rd_data(rx[i]),.rx_count(level[i]),
            .err_clr(clear),.err_status(err[i]),.nack_err_cnt(nacks[i]),.timeout_err_cnt(timeouts[i]),
            .tx_full(),.tx_almost_empty(),.tx_almost_full(),.tx_count(),.bus_active(),
            .rx_full(),.rx_empty(),.rx_almost_full(),.rx_almost_empty(),.scl_o(),.sda_o(),
            .scl_i(scl),.scl_oe_n(scl_release[i]),.sda_i(sda),.sda_oe_n(sda_release[i])
        );
    end endgenerate
    i2c_slave_core peer(
        .clk(clk),.rst_n(i2c && rst_n),.en(en),.tx_fifo_flush(1'b0),.rx_fifo_flush(1'b0),
        .err_cnt_clr(1'b0),.own_addr(7'h52),.stretch_en(1'b0),.timeout_cycles(32'd10000),
        .tx_wr_en(slave_wr),.tx_wr_data(slave_data),.rx_rd_en(1'b0),.err_clr(8'd0),
        .err_status(err[2]),.scl_i(scl),.scl_oe_n(scl_release[2]),
        .busy(),.tx_full(),.tx_empty(),.tx_almost_empty(),.tx_almost_full(),.tx_count(),
        .rx_full(),.rx_empty(),.rx_almost_full(),.rx_almost_empty(),.rx_count(),.rx_rd_data(),
        .timeout_err_cnt(),.tx_udf_cnt(),.scl_o(),.sda_o(),
        .sda_i(sda),.sda_oe_n(sda_release[2])
    );
    wire [145:0] i2c_observed={scl_release,sda_release,busy,tx_empty,err[0],err[1],err[2],
        level[0]!=0?rx[0]:8'd0,level[1]!=0?rx[1]:8'd0,level[0],level[1],nacks[0],nacks[1],timeouts[0],timeouts[1]};
    wire sel,access,pwrite,miso_loop,ready,error,sclk,mosi;
    wire [1:0] cs_n;
    wire [7:0] addr;
    wire [31:0] data,prdata;
    assign {sel,access,pwrite,miso_loop,addr,data}=stim[43:0];
    spi_master_apb_top #(.NUM_CS(2)) sp(
        .clk(clk),.rst_n(!i2c && rst_n),.psel(sel),.penable(access),.pwrite(pwrite),
        .paddr(addr),.pwdata(data),.prdata(prdata),.pready(ready),.pslverr(error),.irq(),
        .spi_sclk(sclk),.spi_mosi(mosi),.spi_miso(miso_loop && mosi),.spi_cs_n(cs_n));
    wire [37:0] sp_observed={ready,error,sclk,mosi,cs_n,(sel && access && !pwrite)?prdata:32'd0};
    assign actual=i2c?i2c_observed:{108'd0,sp_observed};
endmodule
