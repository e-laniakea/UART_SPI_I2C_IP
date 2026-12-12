`timescale 1ns/1ps
// Pin-level timing and recovery tests. No internal state encoding dependencies.
module tb_i2c_recovery;
    reg clk=0, rst_n=0, en=1, push=0, other_sda=1, other_scl=1;
    reg [15:0] div=12, cmd=0;
    reg [31:0] timeout_cycles=0;
    reg [7:0] w1c=0;
    wire scl_out, sda_out, busy, active, empty;
    wire scl=scl_out && other_scl;
    wire sda=sda_out && other_sda;
    wire [7:0] errors;
    wire [15:0] timeouts;
    always #10 clk=~clk;
    i2c_master_core dut(.clk(clk), .rst_n(rst_n), .en(en), .tx_fifo_flush(1'b0),
        .rx_fifo_flush(1'b0), .err_cnt_clr(1'b0), .stop_on_nack(1'b1),
        .prescale(div), .timeout_cycles(timeout_cycles), .tx_wr_en(push),
        .tx_wr_data(cmd), .rx_rd_en(1'b0), .busy(busy), .bus_active(active),
        .tx_empty(empty), .err_clr(w1c), .err_status(errors), .timeout_err_cnt(timeouts),
        .rx_rd_data(), .tx_full(), .tx_almost_full(), .tx_almost_empty(),
        .rx_full(), .rx_empty(), .rx_almost_full(), .rx_almost_empty(),
        .rx_count(), .tx_count(), .nack_err_cnt(), .scl_o(), .sda_o(),
        .scl_i(scl), .scl_oe_n(scl_out), .sda_i(sda), .sda_oe_n(sda_out));
    task automatic write_cmd(input [15:0] word);
        @(negedge clk); cmd=word; push=1;
        @(negedge clk); push=0;
    endtask
    task automatic finish_cmd;
        wait (!busy && empty);
        repeat(4) @(negedge clk);
    endtask
    task automatic clear_errors;
        @(negedge clk); w1c=8'hff;
        @(negedge clk); w1c=0;
    endtask
    task automatic timing(input integer divisor, period, low, hd, high_min);
        time start_edge, fall_edge, rise_edge, prev_rise;
        integer i;
        div=divisor;
        write_cmd(16'h0da4);
        @(negedge sda); start_edge=$time;
        for (i=0;i<10;i=i+1) begin
            @(negedge scl); fall_edge=$time;
            if (!i && fall_edge-start_edge < hd) $fatal(1,"tHD;STA");
            if (i && fall_edge-rise_edge < high_min) $fatal(1,"tHIGH");
            @(posedge scl); rise_edge=$time;
            if (rise_edge-fall_edge < low) $fatal(1,"tLOW");
            if (i && rise_edge-prev_rise != period)
                $fatal(1,"prescale %d period %d ns",divisor,rise_edge-prev_rise);
            prev_rise=rise_edge;
        end
        @(posedge sda);
        if ($time-rise_edge < hd) $fatal(1,"tSU;STO");
        $display("I2C div=%0d period=%0d ns low=%0d ns STOP setup=%0d ns",divisor,
                 period,rise_edge-fall_edge,$time-rise_edge);
        finish_cmd(); clear_errors();
    endtask
    initial begin
        repeat(4) @(negedge clk); rst_n=1;
        timing(124,10000,4700,4000,4000);
        timing(30,2500,1300,600,600);
        timing(12,1000,500,260,260);
        write_cmd(16'h0401); finish_cmd();
        if (errors!==8'h08 || active) $fatal(1,"orphan command");
        clear_errors();
        write_cmd(16'h0100); write_cmd(0); finish_cmd();
        if (errors!==8'h08 || active || !scl || !sda) $fatal(1,"malformed continuation");
        clear_errors();
        // A stalled STOP following command starvation is still a single timeout.
        timeout_cycles=100;
        write_cmd(16'h0100); @(negedge scl); other_scl=0;
        finish_cmd();
        if (errors!==4 || timeouts!==1 || !scl_out || !sda_out) $fatal(1,"timeout cleanup");
        other_sda=0; repeat(12) @(negedge clk); other_scl=1;
        repeat(12) @(negedge clk); clear_errors();
        // SDA stuck after our own failure. Stop after nine unsuccessful pulses.
        write_cmd(16'h2000);
        repeat(9) @(posedge scl);
        finish_cmd();
        if (errors!==4 || timeouts!==2 || !scl_out || !sda_out) $fatal(1,"clear failure");
        clear_errors();
        write_cmd(16'h2000);
        repeat(3) @(negedge scl); other_sda=1;
        finish_cmd();
        if (errors!==0 || active || !scl || !sda) $fatal(1,"clear retry");
        // Never take an observed external START as permission to drive clocks.
        other_sda=0; repeat(12) @(negedge clk);
        write_cmd(16'h2000); finish_cmd();
        if (errors!==8 || !active) $fatal(1,"peer protection");
        timeout_cycles=0; write_cmd(16'h0900);
        repeat(30) @(negedge clk); en=0;
        repeat(2) @(negedge clk);
        if (!scl_out || !sda_out || busy || !active) $fatal(1,"disable while waiting");
        other_sda=1; repeat(12) @(negedge clk); en=1;
        write_cmd(16'h0da4); @(negedge scl); other_scl=0;
        repeat(50) @(negedge clk); en=0;
        repeat(2) @(negedge clk);
        if (!scl_out || !sda_out || busy) $fatal(1,"abort during stretch");
        $display("TB_I2C_RECOVERY PASSED");
        $finish;
    end
    initial begin
        repeat(20000) @(posedge clk);
        $fatal(1,"I2C recovery watchdog");
    end
endmodule
