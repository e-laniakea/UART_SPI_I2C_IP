`timescale 1ns/1ps
// External pins only. 50 MHz PCLK, default 2-stage synchronizers.
module tb_bus_timing;
  reg clk=0, rst_n=0, sel=0, ena=0, wr=0;
  always #10 clk=~clk;
  reg [11:0] addr=0;
  reg [31:0] wd=0, value;
  wire [31:0] rd;
  wire ready, err, scl, sda, sclk, mosi;
  wire [3:0] cs;
  // External jumper with 1 ns flight time, distinct from internal BIT.
  wire #1 miso=mosi;
  serial_subsys_apb_top dut(
    .clk(clk), .rst_n(rst_n), .psel(sel), .penable(ena), .pwrite(wr),
    .paddr(addr), .pwdata(wd), .prdata(rd), .pready(ready), .pslverr(err),
    .uart_rxd(1'b1), .spi_m_sclk(sclk), .spi_m_cs_n(cs),
    .spi_m_mosi(mosi), .spi_m_miso(miso),
    .spi_s_cs_n(1'b1), .spi_s_sclk(1'b0), .spi_s_mosi(1'b0),
    .i2c_m_scl_i(scl), .i2c_m_sda_i(sda),
    .i2c_m_scl_oe_n(scl), .i2c_m_sda_oe_n(sda),
    .i2c_s_scl_i(1'b1), .i2c_s_sda_i(1'b1));
  integer issues=0;
  task automatic apb(input bit write_op, input [11:0] a, input [31:0] d);
    // Caller starts at negedge clk. Back-to-back APB is allowed.
    sel=1; ena=0; wr=write_op; addr=a; wd=d;
    @(negedge clk); ena=1;
    @(posedge clk);
    while(ready===0) @(posedge clk);
    if (ready!==1 || err!==0) $fatal(1,"APB error at %h",a);
    value=rd;
    @(negedge clk); sel=0; ena=0;
  endtask
  task automatic check_spi(input integer div, input integer bit_mode);
    apb(1,12'h108,div); // mode 0, MSB first
    apb(1,12'h104,1 | (bit_mode<<3));
    apb(1,12'h120,8'ha5);
    @(negedge cs[0]); @(posedge cs[0]);
    repeat(10) @(negedge clk);
    apb(0,12'h11c,0);
    if(value[15:0]!==1) $fatal(1,"SPI RX count mismatch");
    apb(0,12'h124,0);
    $display("SPI div=%0d BIT=%0d TX=a5 RX=%02h",div,bit_mode,value[7:0]);
    if(value[7:0]!==8'ha5) issues=issues+1;
  endtask
  // The unacknowledged address is intentional. It induces a legal STOP.
  // Measure START to first falling SCL, shortest low interval, and
  // final SCL rise to STOP. No pad delay or RC model is assumed.
  task automatic i2c_time(input integer div, input integer hd_min,
                          input integer low_min, input integer sto_min);
    time t,hd,lo,sto,period,prev;
    integer k;
    apb(1,12'h308,div);
    apb(1,12'h304,'h21);
    apb(1,12'h320,'hda4); // START + write + STOP
    @(negedge sda); t=$time;
    @(negedge scl); hd=$time-t;
    lo=10000000;
    for(k=0;k<10;k=k+1) begin
      t=$time;
      @(posedge scl);
      if($time-t<lo) lo=$time-t;
      if(k==1) period=$time-prev;
      prev=$time;
      if(k<9) @(negedge scl);
    end
    @(posedge sda); sto=$time-prev;
    $display("I2C prescale=%0d SCL_period=%0d ns tHD_STA=%0d tLOW_min=%0d tSU_STO=%0d ns (required %0d/%0d/%0d)",
             div,period,hd,lo,sto,hd_min,low_min,sto_min);
    if(hd<hd_min || lo<low_min || sto<sto_min) issues=issues+1;
    repeat(300) @(negedge clk);
  endtask
  initial begin
    repeat(5) @(negedge clk);
    rst_n=1;
    apb(1,12'h014,8'h5a);
    repeat(5) @(negedge clk);
    apb(0,12'h014,0);
    $display("APB IRQ_EN first write acknowledged 5a, readback %02h",value[7:0]);
    if(value[7:0]!==8'h5a) issues=issues+1;
    apb(1,12'h014,8'h5a);
    apb(0,12'h014,0);
    if(value[7:0]!==8'h5a) $fatal(1,"APB control failed");
    check_spi(1,1);
    check_spi(1,0);
    check_spi(2,0);
    check_spi(4,0);
    i2c_time(124,4000,4700,4000);
    i2c_time(125,4000,4700,4000);
    i2c_time(30,600,1300,600);
    i2c_time(12,260,500,260);
    // The CTRL shortcut must not clock the bus while flushing.
    apb(1,12'h304,'h63);
    repeat(100) begin
      @(negedge clk);
      if (scl!==1 || sda!==1) $fatal(1,"clear ran during TX flush");
    end
    apb(1,12'h304,'h61);
    @(negedge scl);
    @(posedge scl);
    @(posedge sda);
    repeat(100) @(negedge clk);
    apb(0,12'h304,0);
    if(value!==32'h21) $fatal(1,"CTRL clear pulse readback %h",value);
    apb(0,12'h30c,0);
    if(value[19:17]!==0 || value[1:0]!==0) $fatal(1,"clear failed %h",value);
    $display("I2C CTRL clear, pulse readback and flush priority passed");
    if(issues) $fatal(1,"%0d bus timing cases failed",issues);
    $display("PASS bus timing checks");
    $finish;
  end
  initial begin
    repeat(50000) @(posedge clk);
    $fatal(1,"Bus timing watchdog");
  end
endmodule
