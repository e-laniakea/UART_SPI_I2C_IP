// Separate characterization, not a pass/fail UVM test. 50 MHz, 24 formats.
// Each trial preloads eight bytes, then independently drives the RX pin at
// the requested (not rounded) rate. TX samples use an ideal observer that
// knows every frame boundary. This is deliberately optimistic for TX.
`timescale 1ns/1ps
module uart_rate_probe_tb;
    bit clk, rst_n, en, wr, rd, stop2;
    bit [1:0] width_sel;
    bit has_parity, odd;
    bit suppress_capture;
    logic rxd = 1;
    logic [7:0] din;
    logic [15:0] div;
    bit [7:0] frac;
    bit strict;
    integer profile=0;  // 0=nominal, 1=paired divider vs nominal, 2=paired vs measured peer
    wire [7:0] dout, status;
    wire [15:0] frames, received, parity_errors;
    wire txd, tx_busy, empty, rx_empty;
    always #10 clk = !clk;
    uart_core #(.EXTENDED(1)) dut(
        .clk(clk), .rst_n(rst_n), .en(en), .tx_fifo_flush(1'b0), .rx_fifo_flush(1'b0),
        .loopback_en(1'b0), .err_cnt_clr(1'b0), .baud_div({strict,frac,div}), .data_bits(width_sel),
        .parity_en(has_parity), .parity_odd(odd), .stop_bits(stop2), .timeout_cycles(32'd0),
        .tx_wr_en(wr), .tx_wr_data(din), .rx_rd_en(rd), .rx_rd_data(dout),
        .tx_busy(tx_busy), .tx_empty(empty), .rx_count(received), .rx_empty(rx_empty),
        .err_clr(8'd0), .err_status(status), .frame_err_cnt(frames), .rxd(rxd), .txd(txd),
        .rx_busy(), .rx_full(), .rx_almost_full(), .rx_almost_empty(), .parity_err_cnt(parity_errors),
        .tx_full(), .tx_almost_full(), .tx_almost_empty(), .tx_count()
    );
    localparam N=8;
    reg [7:0] pattern [0:N-1];
    realtime at_edge [0:110];
    logic value [0:110];
    integer count;
    always @(txd) if(en && !suppress_capture) begin
        if (count>=110 || $isunknown(txd)) $fatal(1,"TX unknown or excessive transitions");
        at_edge[count] = $realtime;
        value[count] = txd;
        count++;
    end
    function automatic logic sample(input realtime t);
        integer k;
        begin
            sample=1;
            for(k=0;k<count;k++)
                if (at_edge[k]<=t) sample=value[k];
        end
    endfunction

    function automatic logic [12:0] encode(input logic [7:0] data,input integer width);
        logic parity;
        encode='1;
        encode[0]=0;
        parity=odd;
        for(int b=0;b<width;b++) begin
            encode[b+1]=data[b];
            parity=parity^data[b];
        end
        if(has_parity) encode[1+width]=parity;
    endfunction
    task automatic trial(input integer baud, tick, phase_idx, width, par, stops);
        integer i, j, nrecv, badrx, badtx, badstop, badpar, ferr, symbols;
        logic [12:0] frame, decoded;
        logic [7:0] mask;
        string fmt;
        realtime peer_ns, local_ns, origin, spacing;
        integer q, peer, t, last_level;
        begin
            q=(800000000+baud/2)/baud;  // 50 MHz * 256 / (16*baud)
            peer=baud;
            if (profile!=0) begin
                q=baud==781250 ? 1046 : 523;
                if(profile==2) peer=baud==781250 ? 750000 : 1500000;
            end
            peer_ns=1.0e9/peer;
            local_ns=1.25*q;
            @(negedge clk);
            en=0; rst_n=0; rd=0; wr=0; div=(q>>8)-1; frac=q[7:0]; strict=1; rxd=1;
            width_sel=width-5; has_parity=par!=0; odd=par==2; stop2=stops==2;
            mask=(1<<width)-1;
            symbols=1+width+has_parity+stops;
            fmt=$sformatf("%0d%s%0d",width,par==0?"N":par==1?"E":"O",stops);
            repeat(5) @(negedge clk);
            rst_n=1;
            for(i=0;i<N;i++) begin
                wr=1; din=pattern[i]; @(negedge clk);
            end
            wr=0; count=0; en=1;
            // Vary phase relative to the 16x enable and the system clock.
            #(61.137+phase_idx*(5.0*tick+1.117));
            for(i=0;i<N;i++) begin
                frame=encode(pattern[i],width);
                for(j=0;j<symbols;j++) begin rxd=frame[j]; #(peer_ns); end
            end
            rxd=1;
            wait(empty && !tx_busy);
            #(16.0*local_ns);
            @(negedge clk);
            if ($isunknown({received,frames,status,rx_empty,parity_errors}) || received>16 || (status & 8'hf8))
                $fatal(1,"Unexpected UART status");
            ferr=frames; nrecv=received; badrx=0;
            for(i=0;i<nrecv;i++) begin
                if(rx_empty || $isunknown(dout)) $fatal(1,"Invalid RX FIFO");
                if(i>=N || dout!==(pattern[i]&mask)) badrx++;
                rd=1; @(negedge clk);
            end
            rd=0;
            if(!rx_empty) $fatal(1,"Residual RX bytes");
            // 55 starts with a low start bit followed by a one. The first
            // interval thus measures exactly one bit on the DUT pin.
            if(count<2 || value[0]!==0) $fatal(1,"No TX edges");
            spacing=at_edge[1]-at_edge[0];
            if (spacing!=20*((17*q)/256-q/256)) $fatal(1,"Unexpected first bit width");
            // Check every transition against the rational timebase from
            // the first emitted start. No per-frame resets of phase.
            t=0;last_level=1;
            for(i=0;i<N;i++) begin
                frame=encode(pattern[i],width);
                for(j=0;j<symbols;j++) begin
                    if(last_level!=frame[j]) begin
                        if(t>=count || value[t]!==frame[j] ||
                           (at_edge[t]-at_edge[0]) != 20*(((16*(i*symbols+j)+1)*q)/256-q/256))
                            $fatal(1,"Unexpected TX edge at bit %d",i*symbols+j);
                        last_level=frame[j]; t++;
                    end
                end
            end
            if(t!=count) $fatal(1,"Extra TX transitions");
            badtx=0; badstop=0; badpar=0;
            for(i=0;i<N;i++) begin
                origin=at_edge[0]+20*(((16*i*symbols+1)*q)/256-q/256);
                frame=encode(pattern[i],width);
                decoded='1;
                for(j=0;j<symbols;j++) begin
                    if(sample(origin+(j+0.5)*local_ns)!==frame[j]) $fatal(1,"Local TX mismatch");
                    decoded[j]=sample(origin+(j+0.5)*peer_ns);
                end
                if((decoded[8:1]&mask)!==(pattern[i]&mask)) badtx++;
                if(has_parity && decoded[width+1]!==frame[width+1]) badpar++;
                if(decoded[symbols-1]!==1 || (stop2 && decoded[symbols-2]!==1) || decoded[0]!==0) badstop++;
            end
            $display("%s_CASE B%0d-%s-P%0d frac=%0d peer=%0d target=%0d format=%s phase=%0d div=%0d bit_ns=%0d sent=%0d rx_count=%0d rx_misaligned=%0d frame_err=%0d parity_err=%0d tx_bad_data=%0d tx_bad_framing=%0d tx_bad_parity=%0d",profile==0?"RATE":profile==1?"PAIR":"WIRE",baud,fmt,phase_idx,frac,peer,baud,fmt,phase_idx,div,$rtoi(spacing),N,nrecv,badrx,ferr,parity_errors,badtx,badstop,badpar);
        end
    endtask

    task automatic rate(input integer baud, input integer tick);
        for(int w=5;w<=8;w++)
        for(int parity=0;parity<3;parity++)
        for(int stops=1;stops<=2;stops++)
        for(int p=0; p<(baud>=9600 ? 4 : 1);p++) trial(baud,tick,p,w,parity,stops);
    endtask

    // Intentionally omit the second stop in a stream of 8N1 frames.
    // Observe the current RX contract independently of the TX format.
    task automatic short_stop(input bit strict_mode);
        logic [9:0] data;
        @(negedge clk);
        rst_n=0; en=0; stop2=1; div=26; strict=strict_mode; frac=strict_mode ? 8'd33 : 0; width_sel=3; has_parity=0; odd=0; suppress_capture=1;
        repeat(5) @(negedge clk);
        rst_n=1; en=1;
        #303.137;
        for(int i=0;i<N;i++) begin
            data={1'b1,pattern[i],1'b0};
            for(int j=0;j<10;j++) begin rxd=data[j]; #(1.0e9/115200); end
        end
        repeat(600) @(negedge clk);
        if (strict_mode) begin
            $display("STRICT_STOP received=%0d frame_err=%0d status=%02h last=%02h",received,frames,status,dout);
            if(received!==1 || frames!==7 || status!==2 || dout!==pattern[7]) $fatal(1,"Missing second stop");
            return;
        end
        $display("STOP_PROBE cfg=8N2 peer=8N1 baud=115200 sent=%0d received=%0d frame_err=%0d status=%02h",N,received,frames,status);
        if(received!==N || frames!==0 || status!==0) $fatal(1,"RX stop policy changed, review characterization");
        for(int k=0;k<N;k++) begin
            if (dout!==pattern[k]) $fatal(1,"Unexpected RX data in short-stop probe");
            rd=1; @(negedge clk);
        end
        rd=0;
    endtask
    initial begin
        pattern[0]=8'h55; pattern[1]=8'haa; pattern[2]=8'h00; pattern[3]=8'hff;
        pattern[4]=8'h7f; pattern[5]=8'h80; pattern[6]=8'hc3; pattern[7]=8'h3c;
        rate(1200,2604); rate(2400,1302); rate(4800,651);
        rate(9600,326); rate(14400,217); rate(19200,163); rate(28800,109);
        rate(38400,81); rate(57600,54); rate(76800,41); rate(115200,27);
        rate(230400,14); rate(460800,7); rate(781250,4); rate(921600,3);
        rate(1000000,3); rate(1500000,2); rate(1562500,2); rate(2000000,2);
        rate(3000000,1); rate(3125000,1);
        for(profile=1;profile<3;profile++) begin
            rate(781250,4); rate(1562500,2);
        end
        short_stop(0);
        short_stop(1);
        $display("RATE_PROBE_DONE");
        $finish;
    end
    initial begin repeat(10) #1000000000; $fatal(1,"Rate sweep timeout"); end
endmodule
