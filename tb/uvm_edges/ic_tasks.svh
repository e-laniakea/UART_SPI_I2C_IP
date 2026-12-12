// Rising-edge DUT, falling-edge drive and sample. All comparisons use
// public status, FIFO outputs and the split open-drain pins.
// idx = 3*kind + rate, rate 0/1/2 selects DIV 124/30/12.
// kind 0: equal one-byte reads, 1: A loses on address, 2: A NACKs
// while B continues, 3: equal two-byte reads. For kinds 4..15:
// kind = 4 + 4*path + 2*lose + second. lose 0=A, 1=B. second selects
// the first (0) or second (1) read ACK. path selects NACK+STOP (0),
// standalone STOP (1) or stale writes through STOP (2). The loser
// queues another read behind that STOP to verify automatic recovery.
task automatic drive_i2c(input integer idx, output integer bad, output string metrics);
    integer kind, path, lose, win, second, recovery, collision;
    integer starts, stops, rises, release_bad, ticks, launched;
    integer expected_a, expected_b, w1c_ok, resumed, observed;
    logic [2:0] release18;
    logic prev_scl, prev_sda, a_drives19;
    logic [7:0] a_err, b_err, first, second_byte, third, retry;
    logic [15:0] a_count, b_count;
    begin
        bad=0;
        kind=idx/3;
        recovery=(kind>=4);
        path=recovery ? (kind-4)/4 : -1;
        lose=recovery ? ((kind-4)/2)%2 : 0;
        win=1-lose;
        second=recovery ? kind%2 : 0;
        collision=recovery || kind==2 || kind==1;
        div=(idx%3==0) ? 124 : (idx%3==1) ? 30 : 12;
        rst_n=0; en=0; wr=0; pop=0; slave_wr=0; clear=0;
        slave_data=0; cmd[0]=0; cmd[1]=0;
        repeat(4) @(negedge clk);
        rst_n=1;
        repeat(10) @(negedge clk);
        wr=3; slave_wr=1; slave_data=8'ha5;
        cmd[0]=(kind==1) ? 16'h05a7 : 16'h05a5;
        cmd[1]=16'h05a5;
        @(negedge clk);
        slave_data=8'hff;
        if(!recovery) begin
            cmd[0]=(kind==3) ? 16'h0200 : 16'h1a00;
            cmd[1]=(kind>=2) ? 16'h0200 : 16'h1a00;
            @(negedge clk);
            slave_wr=0;
            wr=(kind==3) ? 3 : (kind==2) ? 2 : 0;
            cmd[0]=16'h1a00; cmd[1]=16'h1a00;
        end else begin
            cmd[lose]=second ? 16'h0200 : (path==0) ? 16'h1a00 : 16'h1200;
            cmd[win]=16'h0200;
            @(negedge clk);
            slave_data=8'hd3;
            if(second) begin
                cmd[lose]=(path==0) ? 16'h1a00 : 16'h1200;
                cmd[win]=16'h0200;
                @(negedge clk);
                slave_data=8'hbe;
            end
            cmd[win]=16'h1a00;
            cmd[lose]=(path==0) ? 16'h05a5 : (path==1) ? 16'h0800 : 16'h0400;
            @(negedge clk);
            slave_wr=0; wr[win]=0;
            if(path==2) begin
                cmd[lose]=16'h0400; @(negedge clk);
                cmd[lose]=16'h0c00; @(negedge clk);
            end
            if(path>0) begin
                cmd[lose]=16'h05a5; @(negedge clk);
            end
            cmd[lose]=16'h1a00;
        end
        @(negedge clk);
        wr=0; en=1;
        prev_sda=sda; prev_scl=scl;
        starts=0; stops=0; rises=0; release_bad=0; ticks=0; launched=0;
        release18=0; a_drives19=0; observed=0;
        // A positive case is bounded by 3 data bytes plus a follow-up read.
        // Keep the original RTL negative control finite even if the peer stalls.
        while(ticks<50000 && !(launched && busy===2'b00 && tx_empty===2'b11)) begin
            @(negedge clk);
            ticks=ticks+1;
            if(busy===2'b11) launched=1;
            if(scl && prev_sda && !sda) starts=starts+1;
            if(scl && !prev_sda && sda) stops=stops+1;
            if(!prev_scl && scl) begin
                rises=rises+1;
                if(rises==18) release18=sda_release;
                if(rises==19) a_drives19=!sda_release[0];
                if(rises==(second ? 27 : 18)) observed=sda_release;
            end
            if(collision && err[lose][1] && !stops &&
               {sda_release[lose],scl_release[lose]}!==2'b11)
                release_bad=release_bad+1;
            prev_sda=sda; prev_scl=scl;
        end
        repeat(20) @(negedge clk);
        a_err=err[0]; b_err=err[1];
        a_count=level[0]; b_count=level[1];
        expected_a=recovery ? 2+second : (kind==3) ? 2 : (kind==1) ? 0 : 1;
        expected_b=recovery ? 2+second : (kind>=2) ? 2 : 1;
        if(!launched || ticks>=50000 || {scl,sda,tx_empty,busy}!==6'b111100) bad++;
        if(starts!=1+recovery || stops!=1+recovery || rises<19) bad++;
        if(release_bad || err[lose]!== (collision ? 8'h02 : 8'h00) ||
           err[win]!==0 || err[2]!==0) bad++;
        if({nacks[0],nacks[1],timeouts[0],timeouts[1]}!==64'b0) bad++;
        if(a_count!==expected_a || b_count!==expected_b) bad++;
        if(kind==2 || recovery) begin
            if(observed!==(lose ? 3'b110 : 3'b101)) bad++;
            if(!second && !lose && a_drives19!==0) bad++;
            if(second && release18!==3'b100) bad++;
        end else if(release18!==((kind==3) ? 3'b100 : 3'b111)) bad++;
        first=rx[win]; second_byte=0; third=0; retry=0; resumed=0; w1c_ok=0;
        if(first!==8'ha5 || (kind!=1 && rx[lose]!==8'ha5)) bad++;
        if(expected_b>=2) begin
            pop=(kind==2) ? 2'b10 : 2'b11;
            @(negedge clk); pop=0;
            second_byte=rx[win];
            if(second_byte!==8'hff) bad++;
            if((kind==3 || second) && rx[lose]!==8'hff) bad++;
        end
        if(second) begin
            pop=3; @(negedge clk); pop=0;
            third=rx[win];
            if(third!==8'hd3) bad++;
        end
        if(recovery) begin
            retry=rx[lose];
            resumed=(retry===(second ? 8'hbe : 8'hd3) &&
                     level[lose]===1 && level[win]===1 && starts==2 && stops==2);
            if(!resumed) bad++;
            clear=8'h02; @(negedge clk); clear=0;
            w1c_ok=(err[lose]===0 && err[win]===0);
            if(!w1c_ok) bad++;
        end
        metrics=$sformatf("kind=%0d div=%0d path=%0d lose=%0d second_ack=%0d release18=%03b a_drives19=%0d a_arb=%0d b_arb=%0d a_err=%02h b_err=%02h slave_err=%02h a_count=%0d b_count=%0d first=%02h second=%02h third=%02h starts=%0d stops=%0d rises=%0d release_bad=%0d recovery=%0d retry=%02h w1c=%0d ticks=%0d",
            kind,div,path,lose,second,release18,a_drives19,a_err[1],b_err[1],
            a_err,b_err,err[2],a_count,b_count,first,second_byte,third,starts,stops,
            rises,release_bad,resumed,retry,w1c_ok,ticks);
    end
endtask
