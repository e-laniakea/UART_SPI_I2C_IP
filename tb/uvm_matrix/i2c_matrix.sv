`timescale 1ns/1ps
// 50 MHz subsystem test. Only public APB registers and split open-drain pins
// are observed. The passive decoder never receives the APB command stream.
interface i2cmx_if;
    bit clk=0, rst_n=0, psel=0, penable=0, pwrite=0;
    logic [11:0] paddr=0;
    logic [31:0] pwdata=0;
    wire [31:0] prdata;
    wire pready, pslverr;
    wire [4:0] irq;
    wire mscl, msda, sscl, ssda;
    bit peer_scl=1, peer_sda=1;
    wire scl=mscl & sscl & peer_scl;
    wire sda=msda & ssda & peer_sda;
    int epoch=0;
    always #10 clk=!clk;
endinterface

package i2cmx_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    typedef enum int {WR,RD,RS,NACK,STRETCH,ARB,CLEAR,GAP} operation;
    function automatic int divisor(int khz);
        case(khz) 100:return 124; 400:return 30; default:return 12; endcase
    endfunction
    function automatic int bit_period(int khz);
        return 50000 / khz;
    endfunction

    class i2cmx_item extends uvm_sequence_item;
        `uvm_object_utils(i2cmx_item)
        int khz, addr, len;
        operation op;
        byte unsigned tx_data[$], rx_data[$];
        function new(string name="item"); super.new(name); endfunction
        function string label();
            string id;
            id = $sformatf("K%0d-A%02h-L%0d-%s",khz,addr[7:0],len,op.name());
            return id.toupper();
        endfunction
    endclass

    class i2cmx_sequence extends uvm_sequence #(i2cmx_item);
        `uvm_object_utils(i2cmx_sequence)
        function new(string name="seq"); super.new(name); endfunction
        task launch(int speed, int target, int count, operation kind);
            i2cmx_item t;
            t=i2cmx_item::type_id::create("t");
            start_item(t);
            t.khz=speed; t.addr=target; t.len=count; t.op=kind;
            // Distinct deterministic payloads for the two directions.
            for(int n=0;n<(kind==RS ? 2 : kind==WR ? count : 0);n++)
                t.tx_data.push_back((target*11 + n*73 + speed/100 + count) & 255);
            if(kind==RD || kind==RS || kind==STRETCH)
                for(int n=0;n<count;n++)
                    t.rx_data.push_back((target*7 + n*53 + speed/100 + count + 8'h80) & 255);
            finish_item(t);
        endtask
        task body();
            int speeds[3]='{100,400,1000};
            int addresses[3]='{8,58,119};
            int lengths[4]='{1,2,8,16};
            foreach(speeds[s]) begin
                foreach(addresses[a]) foreach(lengths[l])
                    for(int k=0;k<3;k++) launch(speeds[s],addresses[a],lengths[l],operation'(k));
                for(int k=3;k<8;k++) launch(speeds[s],82,1,operation'(k));
            end
        endtask
    endclass

    class i2cmx_result extends uvm_object;
        i2cmx_item t;
        bit recovery;
        logic [31:0] mstatus,sstatus,mlevel,slevel,counts,mend,send;
        logic [4:0] irq_before,irq_after;
        byte unsigned master_bytes[$],slave_bytes[$];
        int clear_rises, first_timeout, clear_error;
        function new(string name="result"); super.new(name); endfunction
    endclass

    class i2cmx_driver extends uvm_driver #(i2cmx_item);
        `uvm_component_utils(i2cmx_driver)
        virtual i2cmx_if vif;
        uvm_analysis_port #(i2cmx_result) observations;
        function new(string name,uvm_component parent);
            super.new(name,parent);
            observations=new("observations",this);
        endfunction
        task apb(bit write_req,int addr,int data,output logic [31:0] reply);
            int guard=0;
            @(negedge vif.clk);
            vif.psel=1; vif.penable=0; vif.pwrite=write_req;
            vif.paddr=addr; vif.pwdata=data;
            @(negedge vif.clk); vif.penable=1;
            do begin
                @(posedge vif.clk);
                if(++guard>12) `uvm_fatal("APB","PREADY timeout")
            end while(vif.pready===0);
            if(vif.pready!==1 || vif.pslverr!==0 || (!write_req && $isunknown(vif.prdata)))
                `uvm_fatal("APB",$sformatf("APB error %03h",addr))
            reply=vif.prdata;
            @(negedge vif.clk);
            vif.psel=0; vif.penable=0; vif.pwrite=0;
        endtask
        task wr(int addr,int data);
            logic [31:0] value;
            apb(1,addr,data,value);
        endtask
        task rd(int addr,output logic [31:0] value);
            apb(0,addr,0,value);
        endtask
        task cmd(int data);
            logic [31:0] value;
            // A 16-byte transaction can exceed the 16-command TX queue.
            for(int i=0;i<2000;i++) begin
                rd('h31c,value);
                if(value[31:16]<16) begin wr('h320,data); return; end
                repeat(10) @(negedge vif.clk);
            end
            `uvm_fatal("APB","Master TX FIFO failed to drain")
        endtask
        task wait_idle();
            logic [31:0] st,lvl;
            for(int i=0;i<3000;i++) begin
                repeat(40) @(negedge vif.clk);
                rd('h30c,st);
                rd('h31c,lvl);
                if(!st[0] && !lvl[31:16]) return;
            end
            `uvm_fatal("APB","Master did not become idle")
        endtask
        task configure(i2cmx_item t);
            @(negedge vif.clk);
            vif.rst_n=0; vif.peer_scl=1; vif.peer_sda=1;
            repeat(8) @(negedge vif.clk);
            vif.rst_n=1;
            repeat(8) @(negedge vif.clk);
            wr('h408,t.addr); wr('h404,'h21); wr('h414,4);
            wr('h308,divisor(t.khz)); wr('h304,'h21); wr('h314,'h84);
        endtask
        task fault(i2cmx_item t,i2cmx_result obs);
            logic [31:0] value;
            int per;
            per=bit_period(t.khz);
            case(t.op)
                NACK: cmd('hd00 | ((t.addr ^ 1)<<1));
                STRETCH: begin
                    cmd('h501 | (t.addr<<1)); cmd('h1a00);
                    while(!(vif.mscl && !vif.sscl)) @(negedge vif.clk);
                    repeat(per+13) @(negedge vif.clk);
                    wr('h420,t.rx_data[0]);
                end
                ARB: begin
                    cmd('h500 | (t.addr<<1)); cmd('hc39);
                    while(vif.scl) @(negedge vif.clk);
                    vif.peer_sda=0; // contend with the leading one bit
                    while(!vif.irq[3]) @(negedge vif.clk);
                    vif.peer_scl=0;
                    repeat(12) @(negedge vif.clk);
                    vif.peer_sda=1;
                    repeat(60) begin
                        @(negedge vif.clk);
                        if(vif.mscl!==1 || vif.msda!==1)
                            `uvm_fatal("ARB","Master drove bus owned by peer")
                    end
                    vif.peer_sda=0; repeat(20) @(negedge vif.clk);
                    vif.peer_scl=1; repeat(20) @(negedge vif.clk);
                    vif.peer_sda=1;
                end
                GAP: begin
                    wr('h32c,200);
                    cmd('h500 | (t.addr<<1)); // address without continuation
                end
                CLEAR: begin
                    wr('h32c,200);
                    cmd('h100);
                    while(vif.scl) @(negedge vif.clk);
                    vif.peer_scl=0;
                    wait_idle();
                    rd('h328,value);
                    obs.first_timeout=value[31:16];
                    rd('h30c,value);
                    if(value[23:16]!==4 || !vif.msda || !vif.mscl)
                        `uvm_fatal("CLEAR","No initial timeout or drive release")
                    vif.peer_sda=0; repeat(12) @(negedge vif.clk);
                    vif.peer_scl=1; repeat(12) @(negedge vif.clk);
                    wr('h310,'hff);
                    cmd('h2000);
                    // Count every rising edge, including any extra pulses.
                    fork : clear_watch
                        forever begin @(posedge vif.scl); obs.clear_rises++; end
                        begin wait_idle(); repeat(per) @(negedge vif.clk); end
                    join_any
                    disable clear_watch;
                    rd('h30c,value);
                    obs.clear_error=value[23:16];
                    if(value[23:16]!==4 || !vif.msda || !vif.mscl)
                        `uvm_fatal("CLEAR","Stuck-SDA clear did not time out")
                    wr('h310,'hff);
                    cmd('h2000);
                    repeat(3) @(negedge vif.scl);
                    @(negedge vif.clk); vif.peer_sda=1;
                    wait_idle();
                    rd('h30c,value);
                    if(value[23:16]!==0 || !vif.sda || !vif.scl)
                        `uvm_fatal("CLEAR","Clear retry failed")
                end
                default: `uvm_fatal("SEQ","Invalid fault operation")
            endcase
        endtask
        task run_window(i2cmx_item t,bit recovery);
            i2cmx_result obs;
            logic [31:0] data;
            int base;
            obs=new(); obs.t=t; obs.recovery=recovery;
            base=t.addr<<1;
            vif.epoch++;
            repeat(3) @(negedge vif.clk);
            if(recovery) begin
                cmd('h500 | base);
                cmd('hc00 | 8'h96);
            end else if(t.op>RS) fault(t,obs);
            else begin
                foreach(t.rx_data[i]) wr('h420,t.rx_data[i]);
                if(t.tx_data.size()) begin
                    cmd('h500 | base);
                    foreach(t.tx_data[i])
                        cmd('h400 | t.tx_data[i] | ((t.op==WR && i==t.len-1) ? 'h800 : 0));
                end
                if(t.rx_data.size()) begin
                    cmd('h501 | base);
                    foreach(t.rx_data[i]) cmd(i==t.len-1 ? 'h1a00 : 'h200);
                end
            end
            wait_idle();
            repeat(16) @(negedge vif.clk);
            rd('h30c,obs.mstatus); rd('h40c,obs.sstatus);
            rd('h31c,obs.mlevel); rd('h41c,obs.slevel);
            rd('h328,obs.counts);
            obs.irq_before=vif.irq;
            if(obs.mlevel[15:0]>16 || obs.slevel[15:0]>16)
                `uvm_fatal("FIFO","Impossible occupancy")
            repeat(obs.mlevel[15:0]) begin rd('h324,data); obs.master_bytes.push_back(data[7:0]); end
            repeat(obs.slevel[15:0]) begin rd('h424,data); obs.slave_bytes.push_back(data[7:0]); end
            rd('h31c,obs.mend); rd('h41c,obs.send);
            obs.irq_after=vif.irq;
            observations.write(obs);
        endtask
        task run_phase(uvm_phase phase);
            i2cmx_item t;
            logic [31:0] value;
            forever begin
                seq_item_port.get_next_item(t);
                configure(t);
                run_window(t,0);
                if(t.op>RS) begin
                    // Recovery is always checked in the same reset context.
                    wr('h310,'hff); wr('h32c,0);
                    rd('h30c,value);
                    if(value[23:16]!==0 || vif.irq[3])
                        `uvm_fatal("W1C","Status or IRQ retained after W1C")
                    run_window(t,1);
                end
                seq_item_port.item_done();
            end
        endtask
    endclass
    // One passive edge decoder per transfer window. A repeated START or STOP
    // includes a leading SCL rise, which is discarded when SDA changes high
    // in that SCL phase. The byte before each ninth edge is independently
    // reconstructed and both parties' ACK drivers are recorded.
    class i2cmx_trace;
        int starts,stops,acks,nacks,rises,stretch_cycles;
        int tick,last_start,last_fall,last_rise,last_data,pos;
        int low_min=1000000, high_min=1000000, hold_min=1000000;
        int stop_min=1000000, period_min=1000000, period_max=0, setup_min=1000000;
        int start_indices[$];
        byte unsigned octets[$];
        bit ninth[$], ack_m[$], ack_s[$];
        bit prev_scl=1,prev_sda=1,prev_mcl=1,prev_mda=1;
        bit in_frame,first_fall;
        byte unsigned shift;

        function void sample(logic scl,logic sda,logic mcl,logic mda,logic scl_s,logic sda_s);
            tick++;
            if($isunknown({scl,sda,mcl,mda,scl_s,sda_s}))
                `uvm_fatal("WIRE","Unknown I2C line")
            if(prev_mcl && !mcl && prev_mda!=mda)
                `uvm_fatal("WIRE","Master changed SDA simultaneously with falling SCL")
            if(mcl && !scl_s) stretch_cycles++;
            if(prev_sda!=sda) last_data=tick;
            if(prev_scl && scl && prev_sda!=sda) begin
                if(!sda) begin
                    starts++;
                    start_indices.push_back(octets.size());
                    in_frame=1; first_fall=1; pos=0; last_start=tick;
                end else begin
                    stops++; in_frame=0; pos=0;
                    if(last_rise && tick-last_rise<stop_min) stop_min=tick-last_rise;
                end
            end
            if(prev_scl && !scl) begin
                if(first_fall) begin
                    first_fall=0;
                    if(tick-last_start<hold_min) hold_min=tick-last_start;
                end else if(last_rise && tick-last_rise<high_min) high_min=tick-last_rise;
                last_fall=tick;
            end
            if(!prev_scl && scl) begin
                rises++;
                if(last_fall && tick-last_fall<low_min) low_min=tick-last_fall;
                if(in_frame) begin
                    if(tick-last_data<setup_min) setup_min=tick-last_data;
                    // Consecutive SCL rises within each byte and ACK slot.
                    // Inter-byte pauses and START/STOP setup are checked apart.
                    if(pos!=0 && last_rise) begin
                        if(tick-last_rise<period_min) period_min=tick-last_rise;
                        if(tick-last_rise>period_max) period_max=tick-last_rise;
                    end
                    if(pos==8) begin
                        octets.push_back(shift);
                        ninth.push_back(sda); ack_m.push_back(!mda); ack_s.push_back(!sda_s);
                        if(sda) nacks++; else acks++;
                        pos=0;
                    end else begin shift={shift[6:0],sda}; pos++; end
                end
                last_rise=tick;
            end
            prev_scl=scl; prev_sda=sda; prev_mcl=mcl; prev_mda=mda;
        endfunction
    endclass

    class i2cmx_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(i2cmx_scoreboard)
        virtual i2cmx_if vif;
        uvm_analysis_imp #(i2cmx_result,i2cmx_scoreboard) input_results;
        i2cmx_trace live,exception_trace;
        i2cmx_result exception_result;
        int epoch,rows,normals,exceptions;
        int speed_bin,address_bin,length_bin,op_bin;
        bit seen[string];

        covergroup transfers;
            option.per_instance=1;
            speed: coverpoint speed_bin {bins s[]={100,400,1000};}
            target: coverpoint address_bin {bins a[]={8,58,119};}
            length: coverpoint length_bin {bins n[]={1,2,8,16};}
            command: coverpoint op_bin {bins k[]={0,1,2};}
            matrix: cross speed,target,length,command;
        endgroup
        covergroup faults;
            option.per_instance=1;
            speed: coverpoint speed_bin {bins s[]={100,400,1000};}
            scenario: coverpoint op_bin {bins k[]={3,4,5,6,7};}
            matrix: cross speed,scenario;
        endgroup

        function new(string name,uvm_component parent);
            super.new(name,parent);
            input_results=new("input_results",this);
            transfers=new(); faults=new();
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(posedge vif.clk);
                if(vif.epoch!=epoch) begin
                    live=new(); epoch=vif.epoch;
                end
                if(live!=null && vif.rst_n)
                    live.sample(vif.scl,vif.sda,vif.mscl,vif.msda,vif.sscl,vif.ssda);
            end
        endtask

        function void check_timing(i2cmx_item t);
            int low_limit,hi_limit;
            case(t.khz)
                100: begin low_limit=235; hi_limit=200; end
                400: begin low_limit=65; hi_limit=30; end
                default: begin low_limit=25; hi_limit=13; end
            endcase
            if(live.period_min!=bit_period(t.khz) || live.period_max!=bit_period(t.khz) ||
               live.low_min<low_limit || live.high_min<hi_limit || live.hold_min<hi_limit ||
               live.stop_min<hi_limit || live.setup_min<1 || live.stop_min==1000000 ||
               live.hold_min==1000000 || live.high_min==1000000)
                `uvm_fatal("TIMING",$sformatf("%s period=%0d..%0d low=%0d high=%0d hd=%0d sto=%0d setup=%0d",
                    t.label(),live.period_min,live.period_max,live.low_min,live.high_min,
                    live.hold_min,live.stop_min,live.setup_min))
        endfunction

        function void check_wire(i2cmx_result o);
            i2cmx_item t;
            byte unsigned expected[$];
            bit ack_by_master[$],nak[$];
            int nstart;
            t=o.t; nstart=1;
            if(o.recovery || t.op==WR || t.op==RS || t.op==GAP || t.op==NACK) begin
                expected.push_back((t.addr ^ ((t.op==NACK && !o.recovery) ? 1 : 0))<<1);
                ack_by_master.push_back(0); nak.push_back(t.op==NACK && !o.recovery);
                if(o.recovery) begin
                    expected.push_back('h96); ack_by_master.push_back(0); nak.push_back(0);
                end else foreach(t.tx_data[i]) begin
                    expected.push_back(t.tx_data[i]); ack_by_master.push_back(0); nak.push_back(0);
                end
            end
            if(!o.recovery && (t.op==RD || t.op==RS || t.op==STRETCH)) begin
                if(t.op==RS) nstart=2;
                expected.push_back((t.addr<<1)|1); ack_by_master.push_back(0); nak.push_back(0);
                foreach(t.rx_data[i]) begin
                    expected.push_back(t.rx_data[i]); ack_by_master.push_back(1);
                    nak.push_back(i==t.rx_data.size()-1);
                end
            end
            if(live.starts!=nstart || live.stops!=1 || live.start_indices[0]!=0 ||
               (nstart==2 && live.start_indices[1]!=3) ||
               live.rises!=9*expected.size()+nstart || live.octets.size()!=expected.size())
                `uvm_fatal("FRAME",$sformatf("%s starts=%0d stops=%0d rises=%0d bytes=%0d expected=%0d",
                    t.label(),live.starts,live.stops,live.rises,live.octets.size(),expected.size()))
            foreach(expected[i]) begin
                if(live.octets[i]!=expected[i] || live.ninth[i]!=nak[i] ||
                   live.ack_m[i]!=(!nak[i] && ack_by_master[i]) ||
                   live.ack_s[i]!=(!nak[i] && !ack_by_master[i]))
                    `uvm_fatal("DECODE",$sformatf("%s byte=%0d wire=%02h expected=%02h nack=%0d ack_m=%0d ack_s=%0d",
                        t.label(),i,live.octets[i],expected[i],live.ninth[i],live.ack_m[i],live.ack_s[i]))
            end
            check_timing(t);
        endfunction

        function int expected_error(operation op);
            case(op)
                NACK: return 1;
                ARB: return 2;
                GAP,CLEAR: return 4;
                default: return 0;
            endcase
        endfunction

        function void check_apb(i2cmx_result o);
            i2cmx_item t;
            int tx,rx,flags,expected_count;
            t=o.t;
            tx=o.recovery ? 1 : t.op==WR ? t.len : t.op==RS ? 2 : 0;
            rx=(!o.recovery && t.op inside {RD,RS,STRETCH}) ? t.len : 0;
            if(!o.recovery && (tx!=t.tx_data.size() || rx!=t.rx_data.size()))
                `uvm_fatal("LENGTH",$sformatf("%s missing sequence bytes",t.label()))
            flags=(o.recovery || t.op==CLEAR) ? 0 : expected_error(t.op);
            expected_count=t.op==NACK ? 1 : t.op==GAP ? 'h10000 : t.op==CLEAR ? 'h20000 : 0;
            if(o.mstatus[23:16]!==flags[7:0] || o.mstatus[1:0]!==0 ||
               o.sstatus[23:16]!==0 || o.sstatus[0]!==0 || o.counts!==expected_count ||
               vif.sda!==1 || vif.scl!==1)
                `uvm_fatal("FLAGS",$sformatf("%s recovery=%b master=%h slave=%h counts=%h scl=%b sda=%b",
                    t.label(),o.recovery,o.mstatus,o.sstatus,o.counts,vif.scl,vif.sda))
            if(o.mlevel!==rx || o.slevel!==tx || o.mend!==0 || o.send!==0 ||
               o.irq_before[3]!==((rx!=0)||(flags!=0)) || o.irq_before[4] !== (tx!=0) ||
               o.irq_after[3] !== (flags!=0) || o.irq_after[4]!==0)
                `uvm_fatal("FIFO",$sformatf("%s levels=%h/%h empty=%h/%h IRQ=%b/%b",
                    t.label(),o.mlevel,o.slevel,o.mend,o.send,o.irq_before,o.irq_after))
            for(int i=0;i<rx;i++) if(o.master_bytes[i]!=t.rx_data[i])
                `uvm_fatal("RX",$sformatf("%s master FIFO byte %0d",t.label(),i))
            for(int i=0;i<tx;i++) begin
                if(o.recovery) begin
                    if(o.slave_bytes[i]!=8'h96) `uvm_fatal("RX","Wrong recovery byte")
                end else if(o.slave_bytes[i]!=t.tx_data[i])
                    `uvm_fatal("RX",$sformatf("%s slave FIFO byte %0d",t.label(),i))
            end
        endfunction
        function void write(i2cmx_result o);
            i2cmx_item t;
            int tx,rx,starts,stops,ack,nack,stretch,err,pulses;
            string id;
            t=o.t;
            id=t.label();
            if(live==null || vif.epoch!=epoch)
                `uvm_fatal("OBS","No pin observation window")
            check_apb(o);
            if(!o.recovery && t.op==ARB) begin
                if(live.starts!=1 || live.stops!=1 || live.octets.size()!=0)
                    `uvm_fatal("ARB","Arbitration did not terminate before first byte")
            end else if(!o.recovery && t.op==CLEAR) begin
                if(o.first_timeout!=1 || o.clear_rises!=9 || live.stops!=1)
                    `uvm_fatal("CLEAR",$sformatf("timeout=%0d rises=%0d stops=%0d",
                        o.first_timeout,o.clear_rises,live.stops))
            end else check_wire(o);
            if(!o.recovery && t.op==STRETCH && live.stretch_cycles<bit_period(t.khz)+13)
                `uvm_fatal("STRETCH","Requested stretch did not occur")
            if(!o.recovery && t.op>RS) begin
                exception_trace=live;
                exception_result=o;
                return;
            end
            if(seen.exists(id)) `uvm_fatal("DUPLICATE",id)
            if(!(t.khz inside {100,400,1000}) ||
               (!(t.op inside {WR,RD,RS}) && (!o.recovery || t.addr!=82 || t.len!=1)) ||
               ((t.op inside {WR,RD,RS}) && (o.recovery || !(t.addr inside {8,58,119}) ||
                                            !(t.len inside {1,2,8,16}))))
                `uvm_fatal("COVERAGE",$sformatf("Out-of-matrix case %s",id))
            seen[id]=1;
            tx=o.slave_bytes.size(); rx=o.master_bytes.size();
            starts=live.starts; stops=live.stops; ack=live.acks; nack=live.nacks;
            stretch=live.stretch_cycles; err=o.mstatus[23:16]; pulses=0;
            speed_bin=t.khz; address_bin=t.addr; length_bin=t.len; op_bin=t.op;
            if(o.recovery) begin
                if(exception_result==null || exception_result.t!=t || exception_trace==null)
                    `uvm_fatal("PAIR","Recovery missing its paired diagnostic")
                tx+=exception_result.slave_bytes.size(); rx+=exception_result.master_bytes.size();
                starts+=exception_trace.starts; stops+=exception_trace.stops;
                // Bus-clear clocks and a losing address prefix are not bytes.
                if(t.op!=CLEAR && t.op!=ARB) begin
                    ack+=exception_trace.acks; nack+=exception_trace.nacks;
                end
                stretch+=exception_trace.stretch_cycles;
                err=t.op==CLEAR ? exception_result.clear_error : exception_result.mstatus[23:16];
                pulses=exception_result.clear_rises;
                exception_result=null; exception_trace=null;
                faults.sample(); exceptions++;
            end else begin
                transfers.sample(); normals++;
            end
            rows++;
            $display("MATRIX_CASE I2C %s khz=%0d div=%0d addr=%0d len=%0d op=%s tx=%0d rx=%0d starts=%0d stops=%0d ack=%0d nack=%0d period=%0d low=%0d high=%0d stretch=%0d err=%0d recovery=%0d clear_pulses=%0d",
                id,t.khz,divisor(t.khz),t.addr,t.len,t.op.name(),tx,rx,starts,stops,ack,nack,
                live.period_min,live.low_min,live.high_min,stretch,err,o.recovery,pulses);
        endfunction

        function void check_phase(uvm_phase phase);
            if(rows!=123 || normals!=108 || exceptions!=15 || seen.num()!=123 ||
               exception_trace!=null || transfers.get_inst_coverage()<99.999 ||
               faults.get_inst_coverage()<99.999)
                `uvm_error("COVERAGE",$sformatf("rows=%0d normal=%0d fault=%0d crosses=%0.3f/%0.3f",
                    rows,normals,exceptions,transfers.get_inst_coverage(),faults.get_inst_coverage()))
            else
                `uvm_info("I2C_COV","108 transfer combinations and 15 fault/recovery combinations covered",UVM_LOW)
        endfunction
    endclass

    class i2c_matrix_test extends uvm_test;
        `uvm_component_utils(i2c_matrix_test)
        uvm_sequencer #(i2cmx_item) sqr;
        i2cmx_driver drv;
        i2cmx_scoreboard sb;
        virtual i2cmx_if vif;
        function new(string name,uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if(!uvm_config_db#(virtual i2cmx_if)::get(this,"","vif",vif))
                `uvm_fatal("CFG","No matrix interface")
            sqr=new("sqr",this);
            drv=i2cmx_driver::type_id::create("drv",this);
            sb=i2cmx_scoreboard::type_id::create("sb",this);
            drv.vif=vif; sb.vif=vif;
        endfunction
        function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
            drv.observations.connect(sb.input_results);
        endfunction
        task run_phase(uvm_phase phase);
            i2cmx_sequence seq;
            phase.raise_objection(this);
            seq=i2cmx_sequence::type_id::create("seq");
            seq.start(sqr);
            phase.drop_objection(this);
        endtask
        function void final_phase(uvm_phase phase);
            uvm_report_server srv;
            srv=uvm_report_server::get_server();
            if(!srv.get_severity_count(UVM_ERROR) && !srv.get_severity_count(UVM_FATAL) &&
               sb.rows==123) $display("MATRIX_PASS I2C %0d",sb.rows);
        endfunction
    endclass
endpackage

module i2c_matrix_tb;
    import uvm_pkg::*;
    import i2cmx_pkg::*;
    i2cmx_if bus();
    serial_subsys_apb_top #(.FIFO_DEPTH(16),.SYNC_STAGES(2),.FILTER_STAGES(3)) dut(
        .clk(bus.clk),.rst_n(bus.rst_n),.psel(bus.psel),.penable(bus.penable),
        .pwrite(bus.pwrite),.paddr(bus.paddr),.pwdata(bus.pwdata),
        .prdata(bus.prdata),.pready(bus.pready),.pslverr(bus.pslverr),
        .irq_vec(bus.irq),.irq_any(),.uart_rxd(1'b1),.uart_txd(),
        .spi_m_sclk(),.spi_m_mosi(),.spi_m_miso(1'b1),.spi_m_cs_n(),
        .spi_s_cs_n(1'b1),.spi_s_sclk(1'b0),.spi_s_mosi(1'b0),.spi_s_miso_o(),.spi_s_miso_oe_n(),
        .i2c_m_scl_i(bus.scl),.i2c_m_sda_i(bus.sda),.i2c_m_scl_o(),.i2c_m_sda_o(),
        .i2c_m_scl_oe_n(bus.mscl),.i2c_m_sda_oe_n(bus.msda),
        .i2c_s_scl_i(bus.scl),.i2c_s_sda_i(bus.sda),.i2c_s_scl_o(),.i2c_s_sda_o(),
        .i2c_s_scl_oe_n(bus.sscl),.i2c_s_sda_oe_n(bus.ssda));
    initial begin
        uvm_config_db#(virtual i2cmx_if)::set(null,"uvm_test_top","vif",bus);
        run_test("i2c_matrix_test");
    end
    initial begin
        #250000000;
        `uvm_fatal("TIMEOUT","I2C matrix exceeded 250 ms")
    end
endmodule
