`timescale 1ns/1ps
// =============================================================================
// Package: apb_agent_pkg
// Purpose: Reusable AMBA APB3 Master UVM Agent + UVM RAL Adapter.
// =============================================================================
package apb_agent_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class apb_seq_item extends uvm_sequence_item;
        rand bit          is_write;
        rand logic [11:0] addr;
        rand logic [31:0] wdata;
        rand int unsigned idle_cycles; // 0 = back-to-back zero bubble
        bit               allow_during_reset;

        logic [31:0] rdata;
        bit          slverr;
        logic [4:0]  irq_vec;
        int unsigned wait_cycles;

        constraint c_idle_default { soft idle_cycles == 0; }

        `uvm_object_utils_begin(apb_seq_item)
            `uvm_field_int(is_write,           UVM_ALL_ON)
            `uvm_field_int(addr,               UVM_ALL_ON)
            `uvm_field_int(wdata,              UVM_ALL_ON)
            `uvm_field_int(rdata,              UVM_ALL_ON)
            `uvm_field_int(slverr,             UVM_ALL_ON)
            `uvm_field_int(irq_vec,            UVM_ALL_ON)
            `uvm_field_int(idle_cycles,        UVM_ALL_ON)
            `uvm_field_int(wait_cycles,        UVM_ALL_ON)
            `uvm_field_int(allow_during_reset, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "apb_seq_item");
            super.new(name);
            idle_cycles        = 0;
            allow_during_reset = 1'b0;
        endfunction
    endclass

    class apb_driver extends uvm_driver #(apb_seq_item);
        `uvm_component_utils(apb_driver)
        virtual apb_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
                `uvm_fatal("APB_DRV", "Missing apb_vif")
        endfunction

        task run_phase(uvm_phase phase);
            apb_seq_item req;
            vif.psel    <= 1'b0;
            vif.penable <= 1'b0;
            vif.pwrite  <= 1'b0;
            vif.paddr   <= 12'd0;
            vif.pwdata  <= 32'd0;

            forever begin
                seq_item_port.get_next_item(req);

                if (!req.allow_during_reset) begin
                    while (vif.rst_n !== 1'b1) @(posedge vif.clk);
                end

                if (req.idle_cycles > 0) begin
                    vif.psel    <= 1'b0;
                    vif.penable <= 1'b0;
                    repeat (req.idle_cycles) @(posedge vif.clk);
                end

                // SETUP phase: drive right after posedge (negedge for clean setup margin)
                @(negedge vif.clk);
                vif.psel    <= 1'b1;
                vif.penable <= 1'b0;
                vif.pwrite  <= req.is_write;
                vif.paddr   <= req.addr;
                vif.pwdata  <= req.wdata;

                // ACCESS phase
                @(negedge vif.clk);
                vif.penable <= 1'b1;
                req.wait_cycles = 0;
                forever begin
                    @(posedge vif.clk);
                    if (vif.pready === 1'b1) break;
                    req.wait_cycles++;
                end
                #1;
                req.rdata   = vif.prdata;
                req.slverr  = vif.pslverr;
                req.irq_vec = vif.irq_vec;

                // Deassert unless next item drives immediately
                @(negedge vif.clk);
                vif.psel    <= 1'b0;
                vif.penable <= 1'b0;
                vif.pwrite  <= 1'b0;

                seq_item_port.item_done();
            end
        endtask
    endclass

    class apb_monitor extends uvm_monitor;
        `uvm_component_utils(apb_monitor)
        virtual apb_if vif;
        uvm_analysis_port #(apb_seq_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", vif))
                `uvm_fatal("APB_MON", "Missing apb_vif")
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(posedge vif.clk);
                if (vif.rst_n === 1'b1 && vif.psel === 1'b1 &&
                    vif.penable === 1'b1 && vif.pready === 1'b1) begin
                    apb_seq_item t = apb_seq_item::type_id::create("mon_apb");
                    t.is_write = vif.pwrite;
                    t.addr     = vif.paddr;
                    t.wdata    = vif.pwdata;
                    t.rdata    = vif.prdata;
                    t.slverr   = vif.pslverr;
                    t.irq_vec  = vif.irq_vec;
                    ap.write(t);
                end
            end
        endtask
    endclass

    class apb_agent extends uvm_agent;
        `uvm_component_utils(apb_agent)
        apb_driver                  drv;
        uvm_sequencer #(apb_seq_item) sqr;
        apb_monitor                 mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            drv = apb_driver::type_id::create("drv", this);
            sqr = uvm_sequencer#(apb_seq_item)::type_id::create("sqr", this);
            mon = apb_monitor::type_id::create("mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    // UVM RAL <-> APB3 Adapter
    class apb_reg_adapter extends uvm_reg_adapter;
        `uvm_object_utils(apb_reg_adapter)

        function new(string name = "apb_reg_adapter");
            super.new(name);
            supports_byte_enable = 1'b0;
            provides_responses   = 1'b0;
        endfunction

        virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
            apb_seq_item tr = apb_seq_item::type_id::create("ral_apb");
            tr.is_write           = (rw.kind == UVM_WRITE);
            tr.addr               = rw.addr[11:0];
            tr.wdata              = rw.data[31:0];
            tr.idle_cycles        = 0;
            tr.allow_during_reset = 1'b0;
            return tr;
        endfunction

        virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
            apb_seq_item tr;
            if (!$cast(tr, bus_item))
                `uvm_fatal("APB_ADAPT", "Failed to cast apb_seq_item")
            rw.kind   = tr.is_write ? UVM_WRITE : UVM_READ;
            rw.addr   = tr.addr;
            rw.data   = tr.is_write ? tr.wdata : tr.rdata;
            rw.status = tr.slverr ? UVM_NOT_OK : UVM_IS_OK;
        endfunction
    endclass
endpackage
