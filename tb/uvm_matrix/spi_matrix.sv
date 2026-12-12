`timescale 1ns/1ps
// A master under test talks only to a software target. A slave under test
// talks only to a software controller. No DUT pin is looped to another DUT.
interface spi_matrix_if(input wire clk);
    logic rst_n, psel, penable, pwrite, slave;
    logic [1:0] wi;
    logic [7:0] addr;
    logic [31:0] wd;
    logic target_miso, ctrl_clk, ctrl_cs_n, ctrl_mosi;
    wire [31:0] mrd[0:2], srd[0:2];
    wire [2:0] mrdy,srdy,merr,serr,mclk,mmosi,smiso,soe_n;
    wire [7:0] mcs[0:2];
    wire [31:0] rd=slave?srd[wi]:mrd[wi];
    wire rdy=slave?srdy[wi]:mrdy[wi];
    wire err=slave?serr[wi]:merr[wi];
    wire sclk=slave?ctrl_clk:mclk[wi];
    wire [7:0] cs_n=slave?{7'h7f,ctrl_cs_n}:mcs[wi];
    wire dout=slave?smiso[wi]:mmosi[wi];
    wire din=slave?ctrl_mosi:target_miso;
    wire oe_n=slave?soe_n[wi]:1'b0;
endinterface

package spi_matrix_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class spi_job extends uvm_sequence_item;
        `uvm_object_utils(spi_job)
        bit slave,lsb,held,cpol,cpha;
        int wi,width,mode,divider,cs;
        bit [31:0] tx[0:1],peer[0:1];

        function new(string name="spi_job");
            super.new(name);
        endfunction

        function string label();
            return $sformatf("%s-W%0d-M%0d-L%0d-D%0d-C%0d-H%0d",
                slave?"S":"M",width,mode,lsb,divider,cs,held);
        endfunction

        // Two independent streams. Deliberately alternate endpoint bits so
        // the first shift and the boundary between words stay observable.
        function void patterns(bit [31:0] seed);
            bit [31:0] mask;
            mask=32'hffffffff>>(32-width);
            for(int j=0;j<2;j++) begin
                seed=seed^(seed<<13);
                seed=seed^(seed>>17);
                seed=seed^(seed<<5);
                tx[j]=(seed ^ (j?32'h34853f6a:32'hb3cb6d95)) & mask;
                peer[j]=((seed>>3) ^ (j?32'h934688da:32'h65e3ac85)) & mask;
                tx[j][0]=!j; tx[j][width-1]=!j;
                tx[j][1]=j; tx[j][width-2]=j;
                tx[j][2]=0; tx[j][width-3]=1;
                peer[j][0]=j; peer[j][width-1]=!j;
                peer[j][1]=!j; peer[j][width-2]=j;
                peer[j][2]=1; peer[j][width-3]=0;
            end
        endfunction
    endclass

    class spi_result extends uvm_sequence_item;
        `uvm_object_utils(spi_result)
        spi_job job;
        logic [31:0] pin_tx[0:1],pin_rx[0:1],rx[0:1];
        logic [31:0] before_tx,after_tx,after_rx,status,counts,cfg_read,ctrl_read;
        int edges,samples,frames,setup,tail,half;
        function new(string name="spi_result");
            super.new(name);
            for(int j=0;j<2;j++) begin pin_tx[j]=0; pin_rx[j]=0; end
        endfunction
    endclass

    class spi_matrix_seq extends uvm_sequence #(spi_job);
        `uvm_object_utils(spi_matrix_seq)
        function new(string name="spi_matrix_seq");
            super.new(name);
        endfunction
        virtual task body();
            spi_job j;
            int divs[0:5];
            int count;
            divs[0]=0; divs[1]=1; divs[2]=2;
            divs[3]=3; divs[4]=5; divs[5]=11;
            count=0;
            for (int role=0;role<2;role++)
            for (int w=0;w<3;w++)
            for (int m=0;m<4;m++)
            for (int l=0;l<2;l++)
            for (int d=(role?3:0);d<6;d++)
            for (int c=0;c<(role?1:8);c++)
            for (int h=0;h<2;h++) begin
                j=spi_job::type_id::create("job");
                start_item(j);
                j.slave=role; j.wi=w; j.width=8<<w;
                j.mode=m; j.cpol=m[1]; j.cpha=m[0];
                j.lsb=l; j.divider=divs[d]; j.cs=c; j.held=h;
                j.patterns(32'h921ff351^(count*32'h69c89153));
                finish_item(j);
                count++;
            end
        endtask
    endclass

    // Passive pin monitor. Inputs and outputs are reconstructed from the
    // sampled pin levels; it never sees the controller's or target's index.
    class spi_pin_monitor extends uvm_monitor;
        `uvm_component_utils(spi_pin_monitor)
        virtual spi_matrix_if vif;
        function new(string name,uvm_component parent);
            super.new(name,parent);
        endfunction
        virtual task observe(spi_result result);
            spi_job j;
            int tick,h,sel_at,rel_at,edge_at,launch_at,completed,frame_edges;
            int interval,expected,sample_no,word_no,bit_no;
            bit selected,prior_sel,prior_clk,leading,is_sample,changed,launch;
            logic prior_out;
            logic [7:0] allowed;
            j=result.job;
            // SYNC_STAGES=2. External master requests 0 and 1 are clamped.
            h=(j.divider<2 ? 2:j.divider)+1;
            allowed=~(8'b1<<j.cs);
            tick=0; prior_sel=0; prior_clk=j.cpol; prior_out=vif.dout;
            completed=0; launch_at=-50; edge_at=-50; rel_at=-50;
            while(completed<(j.held?1:2) || tick-rel_at<4) begin
                @(posedge vif.clk); #1;
                tick++;
                if(tick>4*j.width*h+24*h+80)
                    `uvm_fatal("SPI_TIME",$sformatf("%s no completion by cycle %0d",j.label(),tick))
                if(vif.cs_n!==8'hff && vif.cs_n!==allowed)
                    `uvm_fatal("SPI_CS",$sformatf("%s cs=%h expected %h or ff",j.label(),vif.cs_n,allowed))
                if(vif.sclk!==1'b0 && vif.sclk!==1'b1)
                    `uvm_fatal("SPI_CLOCK",j.label())
                selected=(vif.cs_n==allowed);
                changed=(vif.sclk!=prior_clk);
                launch=0;
                if(!selected) begin
                    if(vif.sclk!==j.cpol || changed || (j.slave && vif.oe_n!==1'b1))
                        `uvm_fatal("SPI_IDLE",$sformatf("%s cycle=%0d",j.label(),tick))
                    if(prior_sel) begin
                        completed++;
                        result.tail=tick-edge_at;
                        expected=(j.slave||!j.cpha)?h:2*h;
                        if(result.tail!=expected || frame_edges!=(j.held?4:2)*j.width)
                            `uvm_fatal("SPI_TAIL",$sformatf("%s tail=%0d expected=%0d frame_edges=%0d",
                                j.label(),result.tail,expected,frame_edges))
                        rel_at=tick;
                    end
                end else begin
                    if(!prior_sel) begin
                        if(changed || vif.sclk!==j.cpol || completed>=(j.held?1:2))
                            `uvm_fatal("SPI_POLARITY",j.label())
                        if(completed && tick-rel_at!=(j.slave?h+2:h+1))
                            `uvm_fatal("SPI_GAP",$sformatf("%s release gap=%0d",j.label(),tick-rel_at))
                        result.frames++;
                        sel_at=tick; frame_edges=0; launch_at=tick;
                        if(!j.slave && j.cpha && vif.dout!==1'b0)
                            `uvm_fatal("SPI_PRELOAD",j.label())
                    end
                    if(j.slave && vif.oe_n!==(tick-sel_at<2))
                        `uvm_fatal("SPI_OE",$sformatf("%s selected for %0d clocks oe_n=%b",
                            j.label(),tick-sel_at,vif.oe_n))
                    if(changed) begin
                        leading=(vif.sclk!=j.cpol);
                        if(leading!==(frame_edges%2==0))
                            `uvm_fatal("SPI_EDGE",j.label())
                        if(!frame_edges) begin
                            result.setup=tick-sel_at;
                            expected=j.slave ? h+2 : ((h>6?h:6)+(j.cpha?0:h));
                            if(result.setup!=expected)
                                `uvm_fatal("SPI_SETUP",$sformatf("%s setup=%0d expected=%0d",
                                    j.label(),result.setup,expected))
                        end else begin
                            interval=tick-edge_at;
                            expected=(!j.slave && frame_edges==2*j.width) ? 3*h : h;
                            if(interval!=expected)
                                `uvm_fatal("SPI_HALF",$sformatf("%s edge=%0d period=%0d expected=%0d",
                                    j.label(),frame_edges,interval,expected))
                            if(frame_edges==1) result.half=interval;
                        end
                        edge_at=tick;
                        is_sample=leading ^ j.cpha;
                        if(is_sample) begin
                            if(vif.dout!==prior_out || (j.slave && vif.oe_n!==1'b0))
                                `uvm_fatal("SPI_PHASE",$sformatf("%s data changed at sample %0d",j.label(),result.samples))
                            if(result.samples>=2*j.width)
                                `uvm_fatal("SPI_EXTRA",j.label())
                            sample_no=result.samples%j.width;
                            word_no=result.samples/j.width;
                            bit_no=j.lsb ? sample_no : j.width-1-sample_no;
                            result.pin_tx[word_no][bit_no]=vif.dout;
                            result.pin_rx[word_no][bit_no]=vif.din;
                            result.samples++;
                        end else begin
                            launch_at=tick; launch=1;
                        end
                        result.edges++; frame_edges++;
                    end
                    if(prior_sel && vif.dout!==prior_out) begin
                        if(j.slave) begin
                            if(tick-launch_at!=2)
                                `uvm_fatal("SPI_SLAVE_SHIFT",$sformatf("%s data change %0d cycles from launch",j.label(),tick-launch_at))
                        end else if(!launch && !(j.held && !j.cpha && frame_edges==2*j.width && tick-edge_at==h))
                            `uvm_fatal("SPI_MASTER_SHIFT",$sformatf("%s unexpected MOSI transition at %0d",j.label(),tick))
                    end
                end
                prior_sel=selected; prior_clk=vif.sclk; prior_out=vif.dout;
            end
        endtask
    endclass

    class spi_matrix_driver extends uvm_driver #(spi_job);
        `uvm_component_utils(spi_matrix_driver)
        virtual spi_matrix_if vif;
        spi_pin_monitor mon;
        uvm_analysis_port #(spi_result) results;

        function new(string name,uvm_component parent);
            super.new(name,parent);
            results=new("results",this);
        endfunction
        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if(!uvm_config_db#(virtual spi_matrix_if)::get(this,"","vif",vif))
                `uvm_fatal("SPI_IF","Missing SPI interface")
            mon=spi_pin_monitor::type_id::create("monitor",this);
            mon.vif=vif;
        endfunction

        task apb(bit wr,bit [7:0] addr,bit [31:0] value,output logic [31:0] data);
            @(negedge vif.clk);
            vif.addr=addr; vif.wd=value; vif.pwrite=wr; vif.psel=1; vif.penable=0;
            @(negedge vif.clk);
            vif.penable=1;
            @(posedge vif.clk);
            if(vif.rdy!==1'b1 || vif.err!==1'b0)
                `uvm_fatal("SPI_APB",$sformatf("addr=%02h ready=%b err=%b",addr,vif.rdy,vif.err))
            data=vif.rd;
            @(negedge vif.clk);
            vif.psel=0; vif.penable=0; vif.pwrite=0;
        endtask
        task wr(bit [7:0] addr,bit [31:0] value);
            logic [31:0] ignored;
            apb(1,addr,value,ignored);
        endtask
        task rd(bit [7:0] addr,output logic [31:0] data);
            apb(0,addr,0,data);
        endtask

        // Independent target for DUT master. Shifting a reference stream
        // avoids reusing the index formula in the passive pin monitor.
        task target(spi_job j);
            bit [31:0] data;
            bit last,leading;
            int launched;
            last=j.cpol;
            for(int w=0;w<2;w++) begin
                if(!w || !j.held) begin
                    do @(negedge vif.clk); while(vif.cs_n===8'hff);
                end
                data=j.lsb?j.peer[w]:j.peer[w]<<(32-j.width);
                launched=0;
                if(!j.cpha) begin
                    vif.target_miso=j.lsb?data[0]:data[31];
                    data=j.lsb?(data>>1):(data<<1);
                    launched++;
                end else vif.target_miso=~(j.lsb?data[0]:data[31]);
                repeat(2*j.width) begin
                    do @(negedge vif.clk); while(vif.sclk===last);
                    last=vif.sclk;
                    leading=(last!=j.cpol);
                    if(leading==j.cpha && launched<j.width) begin
                        vif.target_miso=j.lsb?data[0]:data[31];
                        data=j.lsb?(data>>1):(data<<1);
                        launched++;
                    end
                end
                if(!j.held || w==1) begin
                    do @(negedge vif.clk); while(vif.cs_n!==8'hff);
                end
            end
        endtask

        // Independent controller for DUT slave. Drive pins half a PCLK
        // away from the active sampling edge of the synchronizers.
        task controller(spi_job j);
            int h;
            bit [31:0] data;
            h=j.divider+1;
            repeat(3) @(negedge vif.clk);
            for(int w=0;w<2;w++) begin
                data=j.lsb?j.peer[w]:j.peer[w]<<(32-j.width);
                if(!w || !j.held) begin
                    vif.ctrl_cs_n=0;
                    vif.ctrl_mosi=j.cpha?1'b0:(j.lsb?data[0]:data[31]);
                    repeat(h+2) @(negedge vif.clk);
                end
                for(int b=0;b<j.width;b++) begin
                    vif.ctrl_clk=!j.cpol;
                    if(j.cpha) vif.ctrl_mosi=j.lsb?data[0]:data[31];
                    repeat(h) @(negedge vif.clk);
                    vif.ctrl_clk=j.cpol;
                    data=j.lsb?(data>>1):(data<<1);
                    if(!j.cpha) begin
                        if(b+1<j.width) vif.ctrl_mosi=j.lsb?data[0]:data[31];
                        else if(!w && j.held) vif.ctrl_mosi=j.lsb?j.peer[1][0]:j.peer[1][j.width-1];
                    end
                    repeat(h) @(negedge vif.clk);
                end
                if(!j.held || w==1) begin
                    vif.ctrl_cs_n=1;
                    #1;
                    if(vif.oe_n!==1'b1) `uvm_fatal("SPI_DESELECT",j.label())
                    repeat(h+2) @(negedge vif.clk);
                end
            end
        endtask

        task execute(spi_job j);
            spi_result r;
            bit [31:0] cfg,ctrl;
            r=spi_result::type_id::create("result");
            r.job=j;
            @(negedge vif.clk);
            vif.rst_n=0; vif.psel=0; vif.penable=0; vif.pwrite=0;
            vif.wi=j.wi; vif.slave=j.slave;
            vif.ctrl_cs_n=1; vif.ctrl_clk=j.cpol; vif.ctrl_mosi=0;
            vif.target_miso=0; vif.addr=0; vif.wd=0;
            repeat(4) @(negedge vif.clk);
            vif.rst_n=1;
            repeat(5) @(negedge vif.clk);
            cfg={10'd0,j.cs[2:0],j.lsb,j.cpha,j.cpol,j.divider[15:0]};
            ctrl=j.slave ? 1 : (j.held ? 32'h21:1);
            wr(8'h08,cfg);
            rd(8'h08,r.cfg_read);
            wr(8'h20,j.tx[0]); wr(8'h20,j.tx[1]);
            rd(8'h1c,r.before_tx);
            if(vif.cs_n!==8'hff || vif.sclk!==j.cpol || (j.slave && vif.oe_n!==1'b1))
                `uvm_fatal("SPI_PRESTART",j.label())
            wr(8'h04,ctrl);
            fork
                mon.observe(r);
                begin
                    if(j.slave) controller(j);
                    else target(j);
                end
            join
            repeat(3) @(negedge vif.clk);
            rd(8'h04,r.ctrl_read);
            rd(8'h1c,r.after_tx);
            rd(8'h24,r.rx[0]); rd(8'h24,r.rx[1]);
            rd(8'h1c,r.after_rx);
            rd(8'h0c,r.status); rd(8'h28,r.counts);
            results.write(r);
        endtask

        virtual task run_phase(uvm_phase phase);
            spi_job j;
            forever begin
                seq_item_port.get_next_item(j);
                execute(j);
                seq_item_port.item_done();
            end
        endtask
    endclass

    class spi_matrix_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(spi_matrix_scoreboard)
        uvm_analysis_imp #(spi_result,spi_matrix_scoreboard) input_port;
        int passed, masters, slaves;
        bit seen[string];
        int observed_width,observed_mode,observed_div,observed_cs;
        bit observed_lsb,observed_hold;

        covergroup master_cross;
            option.per_instance=1;
            width_cp: coverpoint observed_width {bins w[]={8,16,32};}
            mode_cp: coverpoint observed_mode {bins m[]={[0:3]};}
            order_cp: coverpoint observed_lsb {bins o[]={0,1};}
            div_cp: coverpoint observed_div {bins d[]={0,1,2,3,5,11};}
            cs_cp: coverpoint observed_cs {bins c[]={[0:7]};}
            hold_cp: coverpoint observed_hold {bins h[]={0,1};}
            all_master: cross width_cp,mode_cp,order_cp,div_cp,cs_cp,hold_cp;
        endgroup
        covergroup slave_cross;
            option.per_instance=1;
            width_cp: coverpoint observed_width {bins w[]={8,16,32};}
            mode_cp: coverpoint observed_mode {bins m[]={[0:3]};}
            order_cp: coverpoint observed_lsb {bins o[]={0,1};}
            div_cp: coverpoint observed_div {bins d[]={3,5,11};}
            hold_cp: coverpoint observed_hold {bins h[]={0,1};}
            all_slave: cross width_cp,mode_cp,order_cp,div_cp,hold_cp;
        endgroup

        function new(string name,uvm_component parent);
            super.new(name,parent);
            input_port=new("input_port",this);
            master_cross=new(); slave_cross=new();
        endfunction

        virtual function void write(spi_result r);
            spi_job j;
            string id;
            bit ok;
            int expected_half;
            j=r.job; id=j.label(); ok=1;
            expected_half=j.divider<2?3:j.divider+1;
            if(seen.exists(id)) `uvm_fatal("SPI_DUPLICATE",id)
            if(r.cfg_read!=={10'b0,j.cs[2:0],j.lsb,j.mode[0],j.mode[1],j.divider[15:0]} ||
                r.ctrl_read!==(j.held && !j.slave ? 32'h21 : 32'h01) ||
                r.before_tx!==32'h00020000 || r.after_tx!==32'd2 || r.after_rx!==32'd0 ||
                (r.status & 32'h00ff0001)!==32'd0 || r.counts!==32'd0) begin
                `uvm_error("SPI_CSR",$sformatf("%s cfg=%08h ctrl=%08h levels=%h,%h,%h status=%08h counts=%h",
                    id,r.cfg_read,r.ctrl_read,r.before_tx,r.after_tx,r.after_rx,r.status,r.counts))
                ok=0;
            end
            if(r.samples!=2*j.width || r.edges!=4*j.width || r.frames!=(j.held?1:2) ||
                r.half!=expected_half) begin
                `uvm_error("SPI_FRAME",$sformatf("%s samples=%0d edges=%0d frames=%0d half=%0d",
                    id,r.samples,r.edges,r.frames,r.half))
                ok=0;
            end
            for(int w=0;w<2;w++) begin
                if(r.pin_tx[w]!==j.tx[w] || r.pin_rx[w]!==j.peer[w] || r.rx[w]!==j.peer[w]) begin
                    `uvm_error("SPI_DATA",$sformatf("%s word=%0d expected tx/rx %08h/%08h pin tx/rx %08h/%08h FIFO %08h",
                        id,w,j.tx[w],j.peer[w],r.pin_tx[w],r.pin_rx[w],r.rx[w]))
                    ok=0;
                end
            end
            if(!ok) return;
            seen[id]=1; passed++;
            observed_width=j.width; observed_mode=j.mode; observed_lsb=j.lsb;
            observed_div=j.divider; observed_cs=j.cs; observed_hold=j.held;
            if(j.slave) begin slaves++; slave_cross.sample(); end
            else begin masters++; master_cross.sample(); end
            $display("MATRIX_CASE SPI %s role=%s width=%0d mode=%0d cpol=%0d cpha=%0d lsb=%0d div=%0d cs=%0d hold=%0d half=%0d edges=%0d samples=%0d frames=%0d words=2 setup=%0d tail=%0d tx0=%08h tx1=%08h rx0=%08h rx1=%08h",
                id,j.slave?"S":"M",j.width,j.mode,j.cpol,j.cpha,j.lsb,j.divider,j.cs,j.held,
                r.half,r.edges,r.samples,r.frames,r.setup,r.tail,r.pin_tx[0],r.pin_tx[1],r.rx[0],r.rx[1]);
        endfunction
    endclass

    class spi_matrix_test extends uvm_test;
        `uvm_component_utils(spi_matrix_test)
        uvm_sequencer #(spi_job) seqr;
        spi_matrix_driver driver;
        spi_matrix_scoreboard sb;
        function new(string name,uvm_component parent);
            super.new(name,parent);
        endfunction
        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            seqr=new("seqr",this);
            driver=spi_matrix_driver::type_id::create("driver",this);
            sb=spi_matrix_scoreboard::type_id::create("sb",this);
        endfunction
        virtual function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(seqr.seq_item_export);
            driver.results.connect(sb.input_port);
        endfunction
        virtual task run_phase(uvm_phase phase);
            spi_matrix_seq seq;
            phase.raise_objection(this);
            seq=spi_matrix_seq::type_id::create("seq");
            seq.start(seqr);
            phase.drop_objection(this);
        endtask
        virtual function void check_phase(uvm_phase phase);
            if(sb.masters!=2304 || sb.slaves!=144 || sb.passed!=2448 || sb.seen.num()!=2448)
                `uvm_error("SPI_TOTAL",$sformatf("master=%0d slave=%0d passed=%0d",sb.masters,sb.slaves,sb.passed))
        endfunction
        virtual function void report_phase(uvm_phase phase);
            uvm_report_server reports;
            reports=uvm_report_server::get_server();
            $display("MATRIX_COVER SPI master=%0d slave=%0d master_pct=%0.2f slave_pct=%0.2f",
                sb.masters,sb.slaves,sb.master_cross.get_inst_coverage(),sb.slave_cross.get_inst_coverage());
            if(sb.passed==2448 && reports.get_severity_count(UVM_ERROR)==0 &&
               reports.get_severity_count(UVM_FATAL)==0)
                $display("MATRIX_PASS SPI %0d",sb.passed);
        endfunction
    endclass
endpackage

module spi_matrix_tb;
    import uvm_pkg::*;
    import spi_matrix_pkg::*;
    bit clk=0;
    // Board reference clock, 50 MHz. The two #1 observation delays only
    // allow nonblocking assignments and OE propagation to settle.
    always #10 clk=~clk;
    spi_matrix_if bus(clk);
    for(genvar i=0;i<3;i++) begin: g_width
        localparam integer W=8<<i;
        wire sel=bus.psel && bus.wi==i;
        spi_master_apb_top #(.DATA_WIDTH(W),.FIFO_DEPTH(16),.NUM_CS(8),.SYNC_STAGES(2)) master_dut (
            .clk(clk),.rst_n(bus.rst_n),.psel(sel && !bus.slave),.penable(bus.penable),
            .pwrite(bus.pwrite),.paddr(bus.addr),.pwdata(bus.wd),.prdata(bus.mrd[i]),
            .pready(bus.mrdy[i]),.pslverr(bus.merr[i]),.irq(),
            .spi_sclk(bus.mclk[i]),.spi_cs_n(bus.mcs[i]),.spi_mosi(bus.mmosi[i]),.spi_miso(bus.target_miso));
        spi_slave_apb_top #(.DATA_WIDTH(W),.FIFO_DEPTH(16),.SYNC_STAGES(2)) slave_dut (
            .clk(clk),.rst_n(bus.rst_n),.psel(sel && bus.slave),.penable(bus.penable),
            .pwrite(bus.pwrite),.paddr(bus.addr),.pwdata(bus.wd),.prdata(bus.srd[i]),
            .pready(bus.srdy[i]),.pslverr(bus.serr[i]),.irq(),
            .spi_cs_n(bus.ctrl_cs_n),.spi_sclk(bus.ctrl_clk),.spi_mosi(bus.ctrl_mosi),
            .spi_miso_o(bus.smiso[i]),.spi_miso_oe_n(bus.soe_n[i]));
    end
    initial begin
        uvm_config_db#(virtual spi_matrix_if)::set(null,"*","vif",bus);
        run_test("spi_matrix_test");
    end
    initial begin
        #100ms;
        $fatal(1,"SPI matrix watchdog");
    end
endmodule
