`timescale 1ns/1ps
// Two copies of the controller issue concurrent reads on one open-drain bus.
// Observe only pins, FIFO outputs and status ports. No force or state peeking.
module tb_i2c_read_arbitration;
    reg clk=0,rst_n=0,en=0;
    always #10 clk=~clk;
    reg [15:0] div;
    reg [1:0] wr=0;
    reg [15:0] cmd[0:1];
    reg pop_b=0, slave_wr=0;
    reg [7:0] slave_data;
    wire [2:0] scl_release, sda_release;
    wire scl=&scl_release;
    wire sda=&sda_release;
    wire [1:0] busy, tx_empty;
    wire [7:0] err[0:2];
    wire [7:0] rx[0:1];
    wire [15:0] level[0:1];
    genvar i;
    generate for(i=0;i<2;i=i+1) begin: controller
        i2c_master_core dut(
            .clk(clk),.rst_n(rst_n),.en(en),.tx_fifo_flush(1'b0),.rx_fifo_flush(1'b0),
            .err_cnt_clr(1'b0),.stop_on_nack(1'b1),.prescale(div),.timeout_cycles(32'd10000),
            .tx_wr_en(wr[i]),.tx_wr_data(cmd[i]),.tx_empty(tx_empty[i]),.busy(busy[i]),
            .rx_rd_en(i==1?pop_b:1'b0),.rx_rd_data(rx[i]),.rx_count(level[i]),
            .err_clr(8'd0),.err_status(err[i]),
            .scl_i(scl),.scl_oe_n(scl_release[i]),.sda_i(sda),.sda_oe_n(sda_release[i])
        );
    end endgenerate
    i2c_slave_core peer(
        .clk(clk),.rst_n(rst_n),.en(en),.tx_fifo_flush(1'b0),.rx_fifo_flush(1'b0),
        .err_cnt_clr(1'b0),.own_addr(7'h52),.stretch_en(1'b0),.timeout_cycles(32'd10000),
        .tx_wr_en(slave_wr),.tx_wr_data(slave_data),.rx_rd_en(1'b0),.err_clr(8'd0),
        .err_status(err[2]),.scl_i(scl),.scl_oe_n(scl_release[2]),
        .sda_i(sda),.sda_oe_n(sda_release[2])
    );
    integer rises, stops;
    reg [2:0] ack18;
    reg drove_bit19;
    always @(posedge scl) if(en) begin
        rises=rises+1;
        if(rises==18) ack18=sda_release;
        if(rises==19) drove_bit19=!sda_release[0];
    end
    always @(posedge sda) if(en && scl) stops=stops+1;
    // kind 0: same length. kind 1: A loses on address. kind 2: A sends
    // NACK after the first byte while B sends ACK and reads a second byte.
    // kind 3: both ACK then read a second byte, controlling for 0xff integrity.
    task automatic probe(input integer kind,input [15:0] divisor);
        reg [7:0] b_first,b_second;
        reg [15:0] b_count;
        begin
            @(negedge clk); rst_n=0; en=0; div=divisor;
            repeat(4) @(negedge clk);
            rst_n=1; repeat(10) @(negedge clk);
            wr=3; slave_wr=1; slave_data=8'ha5;
            cmd[0]=(kind==1)?16'h05a7:16'h05a5;
            cmd[1]=16'h05a5;
            @(negedge clk); slave_data=8'hff;
            cmd[0]=(kind==3)?16'h0200:16'h1a00; cmd[1]=(kind>=2)?16'h0200:16'h1a00;
            @(negedge clk); slave_wr=0;
            wr=(kind==3)?3:((kind==2)?2:0); cmd[0]=16'h1a00; cmd[1]=16'h1a00;
            @(negedge clk); wr=0;
            rises=0; stops=0; ack18=0; drove_bit19=0;
            en=1;
            wait(busy==3);
            wait(busy==0 && tx_empty==3);
            repeat(20) @(negedge clk);
            if(!scl || !sda || rises<19) $fatal(1,"transaction incomplete");
            if(ack18!==((kind==3)?3'b100:((kind==2)?3'b101:3'b111)))
                $fatal(1,"unexpected SDA ownership at bit 18");
            b_count=level[1]; b_first=rx[1]; b_second=0;
            if(b_count<1 || b_first!==8'ha5) $fatal(1,"B did not receive the first byte");
            if(kind!=1 && kind!=2 && (level[0]!==((kind==3)?2:1) || rx[0]!==8'ha5))
                $fatal(1,"first read by A");
            if(kind!=2 && (err[0]!==((kind==1)?8'h02:8'h00) || err[1]!==0 ||
                          err[2]!==0 || b_count!==((kind==3)?2:1) || stops!=1))
                $fatal(1,"control mismatch");
            if(b_count>=2) begin
                pop_b=1; @(negedge clk); pop_b=0;
                b_second=rx[1];
            end
            if(kind==3 && b_second!==8'hff) $fatal(1,"shared two-byte read");
            $display("I2C kind=%0d div=%0d release18=%03b a_arb=%0d a_drives19=%0d a_err=%02h b_err=%02h slave_err=%02h b_count=%0d first=%02h second=%02h stops=%0d",
                     kind,div,ack18,err[0][1],drove_bit19,err[0],err[1],err[2],
                     b_count,b_first,b_second,stops);
        end
    endtask
    integer k;
    initial begin
        for(k=0;k<4;k=k+1) begin
            probe(k,124); probe(k,30); probe(k,12);
        end
        $display("DONE I2C");
        $finish;
    end
    initial #10000000 $fatal(1,"timeout");
endmodule
