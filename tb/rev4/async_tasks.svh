// Two wired-AND controllers, one slave, no inspection of internal state.
// idx 0..79 = 10*(2*kind + losing_controller) + rate. 80..99: tied reads.
// Kind 0/1: arbitration on address bit 7/6. Kind 2: write data bit 4.
// Kind 3: reader NACK versus ACK. Kind 4: both read two bytes and stop.
// Kind 5: both send a write address then issue a repeated START for the read.
task automatic drive_mix(input integer idx, output integer bad, output string metrics);
    integer kind, rate, lose, win, dl, dw, free_l, free_w, delay_clks;
    integer target, expected_edges, min_high, min_low, high_limit, low_limit;
    integer started, ticks, rises, starts, stops, release_bad, after_stop;
    integer rise_at, fall_at, simultaneous, width, short_pulses;
    logic [37:0] bits_seen, expected_bits;
    logic [2:0] collision_pins;
    logic prev_scl, prev_sda;
    logic [7:0] first_byte, second_byte;
    logic [15:0] a_count, b_count;
    begin
        bad=0;
        kind=(idx>=90) ? 5 : idx/20; rate=idx%10;
        lose=(kind>=4) ? 0 : (idx/10)%2; win=1-lose;
        case(rate)
            0: begin dl=30;  dw=30;  end
            1: begin dl=124; dw=124; end
            2: begin dl=62;  dw=30;  end
            3: begin dl=63;  dw=30;  end
            4: begin dl=64;  dw=30;  end
            5: begin dl=124; dw=30;  end
            6: begin dl=124; dw=12;  end
            7: begin dl=30;  dw=12;  end
            8: begin dl=30;  dw=124; end
            default: begin dl=12; dw=124; end
        endcase
        div[lose]=dl; div[win]=dw;
        // Align physical START despite the different tBUF timers.
        free_l=(dl==124) ? 234 : (dl==12) ? 24 : 64;
        free_w=(dw==124) ? 234 : (dw==12) ? 24 : 64;
        delay_clks=(free_l>free_w) ? free_l-free_w : free_w-free_l;
        high_limit=(dl==12 || dw==12) ? 25 : (dl==30 || dw==30) ? 60 : 250;
        low_limit=(dl==12 || dw==12) ? 25 : (dl==30 || dw==30) ? 65 : 250;
        slave_addr=(kind==0) ? 7'h12 : 7'h52;
        rst_n=1;
        repeat(10) @(negedge clk);
        wr=3;
        case(kind)
            0: begin
                cmd[lose]=16'h0da4; cmd[win]=16'h0d24;
                target=1; expected_edges=10;
                expected_bits={28'd0,8'h24,2'b00};
            end
            1: begin
                cmd[lose]=16'h0de4; cmd[win]=16'h0da4;
                target=2; expected_edges=10;
                expected_bits={28'd0,8'ha4,2'b00};
            end
            2: begin
                cmd[0]=16'h05a4; cmd[1]=16'h05a4;
                @(negedge clk);
                cmd[lose]=16'h0cb4; cmd[win]=16'h0ca4;
                target=13; expected_edges=19;
                expected_bits={19'd0,8'ha4,1'b0,8'ha4,2'b00};
            end
            default: begin
                if(kind==5) begin
                    cmd[0]=16'h05a4; cmd[1]=16'h05a4;
                    @(negedge clk);
                end
                cmd[0]=16'h05a5; cmd[1]=16'h05a5;
                slave_wr=1; slave_data=8'ha5;
                @(negedge clk);
                cmd[lose]=(kind==3) ? 16'h1a00 : 16'h0200;
                cmd[win]=16'h0200; slave_data=8'hff;
                @(negedge clk);
                slave_wr=0;
                if(kind==3) wr[lose]=0;
                cmd[0]=16'h1a00; cmd[1]=16'h1a00;
                target=(kind==5) ? 28 : 18;
                expected_edges=(kind==5) ? 38 : 28;
                expected_bits={(kind==5 ? {8'ha4,2'b01} : 10'd0),
                               8'ha5,1'b0,8'ha5,1'b0,8'hff,1'b1,1'b0};
            end
        endcase
        @(negedge clk);
        wr=0;
        if(free_l>free_w) en[lose]=1;
        else if(free_w>free_l) en[win]=1;
        repeat(delay_clks) @(negedge clk);
        en=3;
        prev_scl=scl; prev_sda=sda;
        started=0; ticks=0; rises=0; starts=0; stops=0; after_stop=0;
        simultaneous=0; release_bad=0; bits_seen=0; collision_pins=0;
        rise_at=-1; fall_at=-1; min_low=65535; min_high=65535; short_pulses=0;
        // Bound the unmodified RTL as well: it can miss complete SCL pulses.
        while(ticks<50000 && !(started && busy===2'b00 && tx_empty===2'b11)) begin
            @(negedge clk);
            ticks=ticks+1;
            if(busy===2'b11) started=1;
            if(scl && prev_sda && !sda) begin
                starts=starts+1;
                if(sda_release[1:0]===2'b00) simultaneous=1;
            end
            if(scl && !prev_sda && sda) stops=stops+1;
            if(prev_scl && !scl) begin
                fall_at=ticks;
                if(rise_at>=0) begin
                    width=ticks-rise_at;
                    if(width<min_high) min_high=width;
                    if(width<high_limit) short_pulses=short_pulses+1;
                end
            end
            if(!prev_scl && scl) begin
                rise_at=ticks;
                width=ticks-fall_at;
                if(width<min_low) min_low=width;
                if(width<low_limit) short_pulses=short_pulses+1;
                rises=rises+1;
                if(stops) after_stop=after_stop+1;
                bits_seen={bits_seen[36:0],sda};
                if(rises==target) collision_pins=sda_release;
            end
            if(kind<4 && (rises>target || err[lose][1]) &&
               {scl_release[lose],sda_release[lose]}!==2'b11)
                release_bad=release_bad+1;
            prev_scl=scl; prev_sda=sda;
        end
        repeat(12) @(negedge clk);
        a_count=level[0]; b_count=level[1];
        if(!started || !simultaneous || ticks>=50000 ||
           {scl,sda,tx_empty,busy}!==6'b111100) bad++;
        if(starts!=(kind==5 ? 2 : 1) || stops!=1 || rises!=expected_edges || after_stop!=0) bad++;
        if(short_pulses || bits_seen!==expected_bits || release_bad) bad++;
        if(collision_pins!==((kind>=4) ? 3'b100 : lose ? 3'b110 : 3'b101)) bad++;
        if(err[lose]!==((kind>=4) ? 8'h00 : 8'h02) || err[win]!==0 || err[2]!==0) bad++;
        if({nacks[0],nacks[1],timeouts[0],timeouts[1]}!==64'd0) bad++;
        first_byte=0; second_byte=0;
        if(kind>=3) begin
            if(level[win]!==2 || level[lose]!==((kind==3) ? 1 : 2)) bad++;
            first_byte=rx[win];
            if(first_byte!==8'ha5 || rx[lose]!==8'ha5) bad++;
            pop=3; @(negedge clk); pop=0;
            second_byte=rx[win];
            if(second_byte!==8'hff || (kind>=4 && rx[lose]!==8'hff)) bad++;
        end else if({a_count,b_count}!==32'd0) bad++;
        metrics=$sformatf("kind=%0d rate=%0d lose=%0d div_a=%0d div_b=%0d target=%0d pins=%03b starts=%0d stops=%0d rises=%0d extra=%0d min_high=%0d min_low=%0d short_pulses=%0d release_bad=%0d bits=%010h a_err=%02h b_err=%02h slave_err=%02h a_count=%0d b_count=%0d first=%02h second=%02h simultaneous=%0d ticks=%0d",
                 kind,rate,(kind>=4 ? -1 : lose),div[0],div[1],target,collision_pins,
                 starts,stops,rises,after_stop,min_high,min_low,short_pulses,release_bad,
                 bits_seen,err[0],err[1],err[2],a_count,b_count,first_byte,second_byte,simultaneous,ticks);
    end
endtask
