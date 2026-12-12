// Public-pin checker. The first 24 jobs preserve the directed probe order.
// For the remaining 256, unpack idx-24 as {old_mode,new_mode,hold,cs,div5,lsb}.
// An unbroken CS retains the first mode throughout the two-word burst.
bit sp_active,sp_hold,sp_held,sp_cs,sp_lsb;
bit [1:0] sp_old,sp_new,sp_mode;
bit [7:0] sp_tx0,sp_tx1;
integer sp_bad,sp_cycle,sp_last,sp_gap,sp_frames,sp_finished,sp_edges,sp_samples;
integer sp_half,sp_edge_at,sp_start,sp_first_setup,sp_last_setup;
logic [1:0] sp_prev_cs;
logic sp_prev_clk,sp_prior,sp_selected;
logic [7:0] sp_word0,sp_word1;

always @(posedge clk) begin
    #1;
    if(sp_active) begin
        sp_cycle=sp_cycle+1;
        if ((^cs_n)===1'bx || (^sclk)===1'bx) sp_bad=sp_bad+1;
        if(sclk!==sp_prev_clk) sp_last=sp_cycle;
        if(sp_prev_cs==2'b11 && cs_n!=2'b11) begin
            sp_frames=sp_frames+1;
            sp_start=sp_cycle;
            sp_mode=(sp_frames==1)?sp_old:sp_new;
            sp_gap=sp_cycle-sp_last;
            sp_prior=sp_prev_clk;
            sp_selected=sclk;
            if(sp_gap<=0 || sclk!==sp_mode[1] || sp_prior!==sclk) sp_bad=sp_bad+1;
            if(cs_n!==((sp_frames==1 || !sp_cs)?2'b10:2'b01)) sp_bad=sp_bad+1;
        end else if(sp_prev_cs!=2'b11 && cs_n!=2'b11) begin
            if(cs_n!==sp_prev_cs) sp_bad=sp_bad+1;
            if(sclk!==sp_prev_clk) begin
                // Check the programmed half-period within each word.
                if((sp_edges%16)!=0 && sp_cycle-sp_edge_at!=sp_half) sp_bad=sp_bad+1;
                if(sp_edges==0 || (sp_edges==16 && !sp_held)) begin
                    sp_last_setup=sp_cycle-sp_start;
                    if(sp_edges==0) sp_first_setup=sp_last_setup;
                    if(sp_last_setup!=6+(sp_mode[0]?0:sp_half)) sp_bad=sp_bad+1;
                end
                sp_edge_at=sp_cycle;
                sp_edges=sp_edges+1;
                if((sclk!=sp_mode[1])!=sp_mode[0]) begin
                    if(sp_samples<8)
                        sp_word0[sp_lsb?sp_samples:7-sp_samples]=mosi;
                    else if(sp_samples<16)
                        sp_word1[sp_lsb?sp_samples-8:15-sp_samples]=mosi;
                    sp_samples=sp_samples+1;
                end
            end
        end else if(sp_prev_cs!=2'b11 && cs_n==2'b11) begin
            sp_finished=sp_finished+1;
            if(sclk!==sp_mode[1] || sclk!==sp_prev_clk ||
               sp_edges!=(sp_held?32:16*sp_finished) ||
               sp_samples!=(sp_held?16:8*sp_finished)) sp_bad=sp_bad+1;
        end
    end
    sp_prev_cs=cs_n;
    sp_prev_clk=sclk;
end

task automatic sp_apb(input bit wr,input bit [7:0] offset,input bit [31:0] value,
                      output logic [31:0] got);
    @(negedge clk); sel=1; access=0; pwrite=wr; addr=offset; data=wr?value:0;
    @(negedge clk); access=1;
    @(posedge clk);
    got=prdata;
    if(ready!==1 || error!==0 || (!wr && got!==value)) sp_bad=sp_bad+1;
    @(negedge clk); sel=0; access=0; pwrite=0; addr=0; data=0;
endtask

task automatic drive_spi(input integer idx,output integer bad,output string metrics);
    integer kind,n,divisor;
    bit [31:0] cfg;
    logic [31:0] dummy,rx0,rx1,level,status;
    sp_active=0;sel=0;access=0;pwrite=0;addr=0;data=0;
    miso_loop=idx>=24;
    if(idx<24) begin
        kind=idx>>3;
        sp_old={idx[2],idx[1]};
        sp_new={(kind==0)?idx[2]:!idx[2],idx[1]};
        sp_hold=0;sp_cs=idx[0];sp_lsb=0;divisor=5;
        sp_tx0=8'h55;sp_tx1=8'haa;
    end else begin
        kind=3;n=idx-24;
        sp_old=n[7:6];sp_new=n[5:4];sp_hold=n[3];sp_cs=n[2];
        divisor=n[1]?5:0;sp_lsb=n[0];
        sp_tx0=8'h9d;sp_tx1=8'h46;
    end
    sp_half=(divisor==0)?3:6;
    sp_held=sp_hold && !sp_cs;
    cfg={12'd0,sp_cs,sp_lsb,sp_new[0],sp_new[1],divisor[15:0]};
    repeat(3) @(negedge clk);
    rst_n=1;
    repeat(6) @(negedge clk);
    sp_bad=0;sp_cycle=0;sp_last=0;sp_gap=-1;sp_frames=0;sp_finished=0;
    sp_edges=0;sp_samples=0;sp_word0=0;sp_word1=0;sp_edge_at=0;
    sp_first_setup=0;sp_last_setup=0;sp_active=1;
    sp_apb(1,8'h08,{13'd0,sp_lsb,sp_old[0],sp_old[1],divisor[15:0]},dummy);
    sp_apb(1,8'h20,sp_tx0,dummy);
    if(kind!=2) sp_apb(1,8'h20,sp_tx1,dummy);
    sp_apb(1,8'h04,sp_hold?32'h21:32'h01,dummy);
    wait(sp_frames>=1);
    repeat(20) @(negedge clk);
    if(kind==2) begin
        wait(sp_finished>=1);
        repeat(12) @(negedge clk);
    end
    sp_apb(1,8'h08,cfg,dummy);
    if(kind==2) sp_apb(1,8'h20,sp_tx1,dummy);
    wait(sp_finished>=(sp_held?1:2));
    repeat(10) @(negedge clk);
    if(sp_frames!=(sp_held?1:2) || sp_finished!=sp_frames ||
       sp_edges!=32 || sp_samples!=16 || sp_word0!==sp_tx0 || sp_word1!==sp_tx1 ||
       sclk!==sp_new[1] || cs_n!==2'b11) sp_bad=sp_bad+1;
    sp_apb(0,8'h08,cfg,dummy);
    sp_apb(0,8'h1c,2,level);
    sp_apb(0,8'h24,miso_loop?sp_tx0:0,rx0);
    sp_apb(0,8'h24,miso_loop?sp_tx1:0,rx1);
    sp_apb(0,8'h1c,0,dummy);
    // Both FIFOs empty and almost empty, idle and no error status.
    sp_apb(0,8'h0c,32'h294,status);
    sp_apb(0,8'h28,0,dummy);
    sp_active=0;
    bad=sp_bad;
    metrics=$sformatf({"kind=%0d old_pol=%0d new_pol=%0d pha=%0d new_pha=%0d next_cs=%0d ",
        "hold=%0d held=%0d div=%0d lsb=%0d prior_sclk=%0d at_cs_sclk=%0d stable_clocks=%0d same_edge=%0d ",
        "frames=%0d edges=%0d samples=%0d half=%0d setup0=%0d setup_last=%0d ",
        "tx0=%02h tx1=%02h rx0=%02h rx1=%02h level=%0d status=%08h"},
        kind,sp_old[1],sp_new[1],sp_old[0],sp_new[0],sp_cs,
        sp_hold,sp_held,divisor,sp_lsb,sp_prior,sp_selected,sp_gap,sp_gap==0,
        sp_frames,sp_edges,sp_samples,sp_half,sp_first_setup,sp_last_setup,
        sp_word0,sp_word1,rx0[7:0],rx1[7:0],level,status);
endtask
