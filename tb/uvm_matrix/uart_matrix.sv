`timescale 1ns/1ps
// 50 MHz APB and DUT. No loopback or hierarchical DUT access.
// The independent peer drives nominal rates. TX is judged against the
// integer divider contract, with quantization reported separately.
interface uart_matrix_if(input logic clk);
    logic rst_n=0,psel=0,penable=0,pwrite=0,rxd=1;
    logic [7:0] paddr=0;
    logic [31:0] pwdata=0;
    wire [31:0] prdata;
    wire pready,pslverr,irq,txd;
    bit capture=0;
    time tx_times[$];
    logic tx_values[$];
    // This observer sees every output transition, including glitches.
    always @(txd) if (capture) begin
        tx_times.push_back($time);
        tx_values.push_back(txd);
    end
    task automatic apb(input bit wr,input byte unsigned addr,input logic [31:0] data,
                       output logic [31:0] value);
        @(negedge clk);
        psel=1;penable=0;pwrite=wr;paddr=addr;pwdata=data;
        @(negedge clk);
        penable=1;
        @(posedge clk);
        if (pready!==1 || pslverr!==0)
            uvm_pkg::uvm_report_fatal("UART_APB",$sformatf("addr=%02h wr=%0d ready=%b error=%b",addr,wr,pready,pslverr));
        value=prdata;
        @(negedge clk);
        psel=0;penable=0;pwrite=0;
    endtask
endinterface

package uart_matrix_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    function automatic int baud_for(int i);
        case (i)
            0:return 9600;
            1:return 19200;
            2:return 38400;
            3:return 57600;
            4:return 115200;
            5:return 230400;
            6:return 460800;
            7:return 781250;
            8:return 1562500;
            9:return 3125000;
            default:return 0;
        endcase
    endfunction

    class uart_job extends uvm_sequence_item;
        `uvm_object_utils(uart_job)
        int width,parity,stops,rate_index,baud,divisor;
        bit [7:0] ta,tb,ra,rb;
        logic [31:0] reads[$];
        time edge_t[$];
        logic edge_v[$];
        realtime peer_frame;
        function new(string name="uart_job"); super.new(name); endfunction
        function string par_name();
            case(parity)
                0:return "N";
                1:return "E";
                default:return "O";
            endcase
        endfunction
        function string label_id();
            return $sformatf("UART_D%0d_%s_S%0d_B%0d",width,par_name(),stops,baud);
        endfunction
        function int symbols(); return 1+width+(parity!=0)+stops; endfunction
        function bit with_skew(); return rate_index==4 || rate_index>=7; endfunction
    endclass

    class uart_matrix_seq extends uvm_sequence #(uart_job);
        `uvm_object_utils(uart_matrix_seq)
        function new(string name="uart_matrix_seq"); super.new(name); endfunction
        virtual task body();
            uart_job j;
            for(int b=0;b<10;b++)
                for(int d=5;d<=8;d++)
                    for(int p=0;p<3;p++)
                        for(int s=1;s<=2;s++) begin
                            j=uart_job::type_id::create("format");
                            start_item(j);
                            j.width=d; j.parity=p; j.stops=s; j.rate_index=b;
                            j.baud=baud_for(b);
                            j.divisor=(50000000+8*j.baud)/(16*j.baud)-1;
                            // First LSB=1. Last symbol before the stop field=0
                            // for every width/parity so both stop boundaries are visible.
                            j.ta=(p==2)?8'h01:8'h05;
                            j.tb=8'hda;
                            j.ra=8'hb5; j.rb=8'h4a;
                            finish_item(j);
                        end
        endtask
    endclass

    class uart_matrix_driver extends uvm_driver #(uart_job);
        `uvm_component_utils(uart_matrix_driver)
        virtual uart_matrix_if vif;
        uvm_analysis_port #(uart_job) observed;
        function new(string name,uvm_component parent);
            super.new(name,parent);
            observed=new("observed",this);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if(!uvm_config_db#(virtual uart_matrix_if)::get(this,"","vif",vif))
                `uvm_fatal("UART_IF","No UART interface")
        endfunction
        task wr(input byte unsigned addr,input logic [31:0] value);
            logic [31:0] unused;
            vif.apb(1,addr,value,unused);
        endtask
        task rd(input byte unsigned addr,uart_job j);
            logic [31:0] value;
            vif.apb(0,addr,0,value);
            j.reads.push_back(value);
        endtask
        task snapshot(uart_job j,int words);
            repeat(12) @(posedge vif.clk);
            rd('h0c,j); rd('h28,j); rd('h1c,j);
            repeat(words) rd('h24,j);
            rd('h1c,j);
        endtask
        task clear_errors();
            wr('h10,'hff);   // W1C sticky status
            wr('h04,'h11);   // leave enabled, clear error counters
        endtask
        task peer(uart_job j,bit [7:0] value,real period,bit wrong_parity,bit bad_stop);
            bit par;
            par=(j.parity==2);
            vif.rxd=0; #(period);
            for(int i=0;i<j.width;i++) begin
                vif.rxd=value[i];par=par ^ value[i];#(period);
            end
            if(j.parity!=0) begin
                vif.rxd=par ^ wrong_parity;#(period);
            end
            // This receiver checks only the first stop bit. The second
            // is driven as spacing and checked independently on TXD.
            vif.rxd=!bad_stop;#(period);
            vif.rxd=1;
            if(j.stops==2) #(period);
        endtask
        task exercise(uart_job j);
            real period,offset_period;
            realtime started;
            logic [31:0] cfg;
            period=1.0e9/j.baud;
            cfg=j.divisor | ((j.width-5)<<16);
            cfg[18]=(j.parity!=0);cfg[19]=(j.parity==2);cfg[20]=(j.stops==2);
            @(negedge vif.clk);vif.rst_n=0;vif.rxd=1;
            repeat(4) @(negedge vif.clk);
            vif.rst_n=1;
            repeat(6) @(posedge vif.clk);
            rd('h00,j);
            wr('h2c,0);     // timeout off during slow peer frames
            wr('h08,cfg);rd('h08,j);
            wr('h20,j.ta);wr('h20,j.tb);rd('h1c,j);
            vif.tx_times.delete();vif.tx_values.delete();vif.capture=1;
            wr('h04,1);rd('h04,j);
            fork
                begin
                    #3.273;
                    started=$realtime;
                    peer(j,j.ra,period,0,0);
                    j.peer_frame=$realtime-started;
                    peer(j,j.rb,period,0,0);
                end
                begin
                    // Allow time for both frames even when the programmed
                    // TX rate is lower than the independent peer's rate.
                    #(20.0*16*(j.divisor+1)*(2*j.symbols()+1));
                end
            join
            snapshot(j,2);
            if(j.parity!=0) begin
                peer(j,8'h67,period,1,0);
                snapshot(j,0);
                clear_errors();
                snapshot(j,0);
            end
            peer(j,8'h53,period,0,1);
            snapshot(j,0);
            clear_errors();
            snapshot(j,0);
            peer(j,8'h8f,period,0,0);
            snapshot(j,1);
            if(j.with_skew()) begin
                for(int delta=-2;delta<=2;delta+=4) begin
                    offset_period=1.0e9/(j.baud*(1.0+delta/100.0));
                    #7.127;
                    peer(j,8'h55,offset_period,0,0);
                    peer(j,8'haa,offset_period,0,0);
                    snapshot(j,2);
                end
            end
            vif.capture=0;
            j.edge_t=vif.tx_times;
            j.edge_v=vif.tx_values;
            observed.write(j);
        endtask
        virtual task run_phase(uvm_phase phase);
            uart_job j;
            forever begin
                seq_item_port.get_next_item(j);
                exercise(j);
                seq_item_port.item_done();
            end
        endtask
    endclass

    class uart_matrix_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(uart_matrix_scoreboard)
        uvm_analysis_imp #(uart_job,uart_matrix_scoreboard) actual;
        int passed,attempted,cw,cp,cs,cb;
        bit [239:0] hit;
        bit good;
        string case_id;
        covergroup formats;
            option.per_instance=1;
            wd: coverpoint cw {bins widths[]={[5:8]};}
            pa: coverpoint cp {bins modes[]={[0:2]};}
            st: coverpoint cs {bins counts[]={[1:2]};}
            br: coverpoint cb {bins rates[]={[0:9]};}
            all_formats: cross wd,pa,st,br;
        endgroup
        function new(string name,uvm_component parent);
            super.new(name,parent);
            actual=new("actual",this);
            formats=new();
        endfunction
        function void mismatch(string description);
            if(good) begin
                `uvm_error("UART_MATRIX",$sformatf("%s %s",case_id,description))
            end
            good=0;
        endfunction
        function void regcheck(uart_job j,string label_text,logic [31:0] wanted,
                               logic [31:0] mask=32'hffff_ffff);
            logic [31:0] value;
            if(j.reads.size()==0) begin mismatch("missing APB read");return;end
            value=j.reads.pop_front();
            if((value & mask)!==(wanted & mask))
                mismatch($sformatf("%s expected=%08h got=%08h mask=%08h",label_text,wanted,value,mask));
        endfunction
        function void check_snapshot(uart_job j,int words,int faults,byte unsigned first=0,second=0);
            int mask;
            mask=(1<<j.width)-1;
            regcheck(j,"sticky errors and busy",faults<<16,'h00ff0003);
            regcheck(j,"frame/parity counters",faults==2?'h10000:faults);
            regcheck(j,"FIFO levels",words);
            if(words>=1) regcheck(j,"RX byte 0",first & mask);
            if(words>=2) regcheck(j,"RX byte 1",second & mask);
            regcheck(j,"FIFO drained",0);
        endfunction
        // Decode both pin frames from every observed TXD transition.
        // Also require each transition at its contract boundary, including
        // the exact interval between the final data/parity and second start.
        function void check_tx(uart_job j,output int period,frame,stop_len);
            int pos,n,cpb,ep,begin_stop;
            time base,at;
            logic old,sym;
            bit [7:0] payload,decoded;
            period=0;frame=0;stop_len=0;
            cpb=(j.divisor+1)*16;
            n=1+j.width+(j.parity!=0)+j.stops;
            if(j.edge_t.size()<4 || j.edge_t.size()!=j.edge_v.size()) begin
                mismatch("missing TX transitions");return;
            end
            pos=0;old=1;base=j.edge_t[0];begin_stop=0;
            period=(j.edge_t[1]-base)/20;
            if(period!=cpb) mismatch("TX start-bit width");
            for(int frame_idx=0;frame_idx<2;frame_idx++) begin
                payload=(frame_idx ? j.tb : j.ta) & ((1<<j.width)-1);
                decoded=0;
                for(int k=0;k<n;k++) begin
                    at=base+20*cpb*(frame_idx*n+k);
                    if(k==0) sym=0;
                    else if(k<=j.width) sym=payload[k-1];
                    else if(k==j.width+1 && j.parity!=0) sym=(^payload) ^ (j.parity==2);
                    else sym=1;
                    if(sym!=old) begin
                        if(pos>=j.edge_t.size()) begin mismatch("truncated TX frame");return;end
                        if(j.edge_t[pos]!==at || j.edge_v[pos]!==sym)
                            mismatch($sformatf("TX edge %0d at %0d expected %0d",pos,j.edge_t[pos],at));
                        if(!frame_idx && k==n-j.stops) begin_stop=pos;
                        if(frame_idx && k==0) begin
                            frame=(j.edge_t[pos]-base)/20;
                            stop_len=(j.edge_t[pos]-j.edge_t[begin_stop])/20;
                        end
                        pos++;
                    end
                    // Independent center-bit sample from the measured waveform.
                    if(k>=1 && k<=j.width) begin
                        ep=0;
                        while(ep<j.edge_t.size() && j.edge_t[ep]<=at+10*cpb) ep++;
                        if(ep==0) mismatch("no TX center sample");
                        else decoded[k-1]=j.edge_v[ep-1];
                    end
                    old=sym;
                end
                if(decoded!==payload) mismatch("TX byte mismatch");
            end
            if(pos!=j.edge_t.size()) mismatch("unexpected TX transition");
            if(frame!=cpb*n || stop_len!=cpb*j.stops) mismatch("TX stop interval");
        endfunction
        function void write(uart_job j);
            int code,bit_ticks,frame_ticks,stop_ticks,txrate,peer_rate,ppm,num_skew;
            logic [31:0] cfg;
            real actual_rate;
            attempted++;
            good=1;
            case_id=j.label_id();
            code=(((j.rate_index*4+(j.width-5))*3+j.parity)*2+j.stops-1);
            if(code<0 || code>=240 || hit[code]) mismatch("duplicate or invalid configuration");
            cfg=j.divisor + (j.width-5)*65536 + (j.parity==0?0:j.parity==1?'h40000:'hc0000)
                + (j.stops-1)*'h100000;
            regcheck(j,"UART ID",32'h55410100);
            regcheck(j,"configuration",cfg);
            regcheck(j,"TX preload",'h20000);
            regcheck(j,"external mode",1);
            check_snapshot(j,2,0,j.ra,j.rb);
            if(j.parity!=0) begin
                check_snapshot(j,0,1);
                check_snapshot(j,0,0);
            end
            check_snapshot(j,0,2);
            check_snapshot(j,0,0);
            check_snapshot(j,1,0,'h8f);
            if(j.with_skew()) repeat(2) check_snapshot(j,2,0,'h55,'haa);
            if(j.reads.size()!=0) mismatch("unused APB observation");
            check_tx(j,bit_ticks,frame_ticks,stop_ticks);
            peer_rate=int'(j.symbols()*1.0e9/j.peer_frame);
            if(peer_rate!=j.baud) mismatch("peer bit period");
            if(good) begin
                passed++;
                hit[code]=1;
                cw=j.width;cp=j.parity;cs=j.stops;cb=j.rate_index;
                formats.sample();
                actual_rate=50000000.0/bit_ticks;
                txrate=int'(actual_rate);
                ppm=int'((actual_rate/j.baud-1.0)*1.0e6);
                num_skew=j.with_skew()?4:0;
                $display("MATRIX_CASE UART %s clk_hz=50000000 target_baud=%0d div=%0d bit_cycles=%0d tx_baud=%0d err_ppm=%0d bits=%0d parity=%s stops=%0d tx_frames=2 tx_frame_cycles=%0d tx_stop_cycles=%0d rx_frames=3 rx_baud=%0d parity_faults=%0d frame_faults=1 skew_frames=%0d skew_ppm=%0d",
                         case_id,j.baud,j.divisor,bit_ticks,txrate,ppm,j.width,j.par_name(),j.stops,
                         frame_ticks,stop_ticks,peer_rate,j.parity!=0,num_skew,num_skew?20000:0);
            end
        endfunction
        function void check_phase(uvm_phase phase);
            if(attempted!=240 || passed!=240 || !(&hit))
                `uvm_error("UART_CROSS",$sformatf("Passed %0d out of %0d, need 240 unique",passed,attempted))
        endfunction
        function void report_phase(uvm_phase phase);
            uvm_report_server srv;
            srv=uvm_report_server::get_server();
            $display("MATRIX_COVER UART checked=%0d total=240",passed);
            if(passed==240 && (&hit) && srv.get_severity_count(UVM_ERROR)==0 &&
               srv.get_severity_count(UVM_FATAL)==0) $display("MATRIX_PASS UART %0d",passed);
        endfunction
    endclass

    class uart_matrix_test extends uvm_test;
        `uvm_component_utils(uart_matrix_test)
        uvm_sequencer #(uart_job) sqr;
        uart_matrix_driver driver;
        uart_matrix_scoreboard sb;
        function new(string name,uvm_component parent);
            super.new(name,parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr=uvm_sequencer#(uart_job)::type_id::create("sqr",this);
            driver=uart_matrix_driver::type_id::create("driver",this);
            sb=uart_matrix_scoreboard::type_id::create("sb",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sqr.seq_item_export);
            driver.observed.connect(sb.actual);
        endfunction
        task run_phase(uvm_phase phase);
            uart_matrix_seq seq;
            phase.raise_objection(this);
            seq=uart_matrix_seq::type_id::create("seq");
            seq.start(sqr);
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module uart_matrix_tb;
    import uvm_pkg::*;
    import uart_matrix_pkg::*;
    logic clk=0;
    always #10 clk=!clk;
    uart_matrix_if io(clk);
    uart_apb_top dut(.clk(clk),.rst_n(io.rst_n),.psel(io.psel),.penable(io.penable),
        .paddr(io.paddr),.pwrite(io.pwrite),.pwdata(io.pwdata),.prdata(io.prdata),
        .pready(io.pready),.pslverr(io.pslverr),.irq(io.irq),.txd(io.txd),.rxd(io.rxd));
    initial begin
        uvm_config_db#(virtual uart_matrix_if)::set(null,"*","vif",io);
        run_test("uart_matrix_test");
    end
    initial #2s uvm_report_fatal("UART_TIMEOUT","2 s simulation timeout");
endmodule
