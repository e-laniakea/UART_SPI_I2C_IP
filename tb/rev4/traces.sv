`timescale 1ns/1ps
`ifdef MIX
`define TOTAL 100
`else
`define TOTAL 360
`endif
interface bus_if(input wire clk);
    bit rst_n;
    wire [145:0] observed;
`ifdef MIX
    bit [1:0] en,wr,pop;
    bit [6:0] slave_addr;
    bit [15:0] div[0:1],cmd[0:1];
    bit slave_wr;
    bit [7:0] slave_data,clear;
    wire [2:0] scl_release,sda_release;
    wire scl=&scl_release,sda=&sda_release;
    wire [1:0] busy,tx_empty;
    wire [7:0] err[0:2],rx[0:1];
    wire [15:0] level[0:1],nacks[0:1],timeouts[0:1];
    wire [95:0] stimulus={1'b0,rst_n,slave_addr,en,div[0],div[1],wr,pop,cmd[0],cmd[1],slave_wr,slave_data,clear};
    assign {scl_release,sda_release,busy,tx_empty,err[0],err[1],err[2],rx[0],rx[1],
        level[0],level[1],nacks[0],nacks[1],timeouts[0],timeouts[1]}=observed;
    `include "async_tasks.svh"
`else
    bit rxd,sel,enable,wr;
    bit [7:0] addr;
    bit [31:0] data;
    wire [31:0] rd;
    wire ready,error,txd,irq;
    assign {txd,irq,ready,error,rd}=observed[35:0];
    wire [95:0] stimulus={51'b0,rst_n,rxd,sel,enable,wr,addr,data};
    `include "uart_tasks.svh"
`endif
    integer handle,cycles,ordinal;
    bit capturing;
    reg [241:0] previous;
    // Values are observed immediately before each active clock edge.
    // Write every change, plus the exact final cycle count of each case.
    initial begin
        handle=$fopen("events.txt","w");
        if(!handle) $fatal(1,"event file");
    end
    always @(posedge clk) if(capturing) begin
        if($isunknown({stimulus,observed})) $fatal(1,"Unknown port at %0d:%0d",ordinal,cycles);
        if(cycles==0 || previous!=={stimulus,observed})
            $fdisplay(handle,"V %0d %0d %024h %037h",ordinal,cycles,stimulus,observed);
        previous={stimulus,observed};
        cycles=cycles+1;
    end
    task automatic exercise(input integer n,output integer bad,output string metrics);
        @(negedge clk);
        ordinal=n;rst_n=0;
`ifdef MIX
        en=0;slave_wr=0;div[0]=0;div[1]=0;cmd[0]=0;cmd[1]=0;wr=0;pop=0;slave_addr=0;slave_data=0;clear=0;
`else
        rxd=1;sel=0;enable=0;wr=0;addr=0;data=0;
`endif
        cycles=0;capturing=1;
        repeat(4) @(negedge clk);
`ifdef MIX
        drive_mix(n,bad,metrics);
`else
        drive_uart(n,bad,metrics);
`endif
        repeat(3) @(negedge clk);
        capturing=0;
        $fdisplay(handle,"E %0d %0d",n,cycles);
        $fflush(handle);
    endtask
endinterface

package edge_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    class edge_item extends uvm_sequence_item;
        `uvm_object_utils(edge_item)
        int n,bad,cycles;
        string metrics;
        function new(string name="edge_item");super.new(name);endfunction
    endclass
    class edge_seq extends uvm_sequence #(edge_item);
        `uvm_object_utils(edge_seq)
        function new(string name="edge_seq");super.new(name);endfunction
        task body();
            edge_item j;
            for(int n=0;n<`TOTAL;n++)begin
                j=edge_item::type_id::create("case_item");
                start_item(j); j.n=n; finish_item(j);
            end
        endtask
    endclass
    class edge_driver extends uvm_driver #(edge_item);
        `uvm_component_utils(edge_driver)
        virtual bus_if vif;
        uvm_analysis_port #(edge_item) observations;
        function new(string name,uvm_component parent);
            super.new(name,parent); observations=new("observations",this);
        endfunction
        task run_phase(uvm_phase phase);
            edge_item j;
            int bad;
            string metrics;
            forever begin
                seq_item_port.get_next_item(j);
                vif.exercise(j.n,bad,metrics);
                j.bad=bad; j.metrics=metrics; j.cycles=vif.cycles;
                observations.write(j);
                seq_item_port.item_done();
            end
        endtask
    endclass
    class edge_score extends uvm_subscriber #(edge_item);
        `uvm_component_utils(edge_score)
        int n,count,failures;
        bit seen[`TOTAL];
        covergroup cases;
            option.per_instance=1;
            index: coverpoint n { bins all_cases[]={[0:`TOTAL-1]}; }
        endgroup
        function new(string name,uvm_component parent);
            super.new(name,parent); cases=new;
        endfunction
        function void write(edge_item t);
            n=t.n;
            if(n<0 || n>=`TOTAL || seen[n] || t.cycles<10 || t.metrics.len()==0)
                `uvm_fatal("EDGE_PLAN","Bad or duplicate measured result")
            seen[n]=1;count++;cases.sample();
            $display("EDGE_CASE %0d cycles=%0d errors=%0d %s",n,t.cycles,t.bad,t.metrics);
            if(t.bad!=0)begin
                failures++;
                `uvm_error("EDGE_CHECK",$sformatf("index=%0d failed_checks=%0d",n,t.bad))
            end
        endfunction
    endclass
    class edge_test extends uvm_test;
        `uvm_component_utils(edge_test)
        edge_driver drv;
        edge_score score;
        uvm_sequencer #(edge_item) sqr;
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            drv=edge_driver::type_id::create("drv",this);
            score=edge_score::type_id::create("score",this);
            sqr=new("sqr",this);
            if(!uvm_config_db#(virtual bus_if)::get(this,"","vif",drv.vif))
                `uvm_fatal("NO_VIF","missing interface")
        endfunction
        function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
            drv.observations.connect(score.analysis_export);
        endfunction
        task run_phase(uvm_phase phase);
            edge_seq seq=edge_seq::type_id::create("seq");
            phase.raise_objection(this);
            seq.start(sqr);
            if(score.count!=`TOTAL) `uvm_fatal("EDGE_CASES","incomplete sequence")
            $display("EDGE_COMPLETE rows=%0d failed=%0d",score.count,score.failures);
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module serial_trace_tb;
    import uvm_pkg::*;
    import edge_pkg::*;
    bit clk;
    always #10 clk=!clk;
    bus_if vif(clk);
    trial_device fixture(.clk(clk),.stim(vif.stimulus),.actual(vif.observed));
    initial begin
        uvm_config_db#(virtual bus_if)::set(null,"*","vif",vif);
        run_test("edge_test");
    end
    initial #400000000 $fatal(1,"edge timeout");
endmodule
