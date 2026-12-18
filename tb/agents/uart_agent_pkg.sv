`timescale 1ns/1ps
// =============================================================================
// Package: uart_agent_pkg
// Purpose: Independent full-duplex UART VIP Agent:
//          - uart_driver: drives DUT rxd with configurable format (5-8b,
//            odd/even/none parity, 1/2 stop), baud-rate drift injection,
//            parity/frame/break error injection, and narrow false-start glitches.
//          - uart_monitor: independently decodes DUT txd frames & verifies
//            start, data, parity, and stop bits.
// =============================================================================
package uart_agent_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class uart_cfg extends uvm_object;
        `uvm_object_utils(uart_cfg)
        int unsigned bit_clks   = 32;  // Exact clk cycles per UART bit (16*(D+1+F/256))
        logic [1:0]  data_bits  = 2'b11;
        bit          parity_en  = 1'b0;
        bit          parity_odd = 1'b0;
        bit          stop_bits  = 1'b0;
        bit          mon_en     = 1'b0;

        function new(string name = "uart_cfg");
            super.new(name);
        endfunction
    endclass

    class uart_item extends uvm_sequence_item;
        rand logic [7:0] data;
        rand logic [1:0] data_bits;
        rand bit         parity_en;
        rand bit         parity_odd;
        rand bit         stop_bits;
        int unsigned     bit_clks;     // Allows +/- baud drift injection
        bit              bad_parity;
        bit              bad_stop;
        bit              is_break;
        bit              is_glitch;
        int unsigned     glitch_clks;
        int unsigned     break_clks;
        int unsigned     post_idle_clks;

        // Monitor decoded flags
        bit              mon_par_err;
        bit              mon_frm_err;

        `uvm_object_utils_begin(uart_item)
            `uvm_field_int(data,       UVM_ALL_ON)
            `uvm_field_int(data_bits,  UVM_ALL_ON)
            `uvm_field_int(parity_en,  UVM_ALL_ON)
            `uvm_field_int(parity_odd, UVM_ALL_ON)
            `uvm_field_int(stop_bits,  UVM_ALL_ON)
            `uvm_field_int(bit_clks,   UVM_ALL_ON)
            `uvm_field_int(bad_parity, UVM_ALL_ON)
            `uvm_field_int(bad_stop,   UVM_ALL_ON)
            `uvm_field_int(is_break,   UVM_ALL_ON)
            `uvm_field_int(is_glitch,  UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "uart_item");
            super.new(name);
            bit_clks       = 32;
            glitch_clks    = 4;
            break_clks     = 400;
            post_idle_clks = 0;
        endfunction
    endclass

    class uart_driver extends uvm_driver #(uart_item);
        `uvm_component_utils(uart_driver)
        virtual uart_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual uart_if)::get(this, "", "uart_vif", vif))
                `uvm_fatal("UART_DRV", "Missing uart_vif")
        endfunction

        task automatic wait_clks(int unsigned n);
            repeat (n) @(posedge vif.clk);
        endtask

        task run_phase(uvm_phase phase);
            uart_item req;
            vif.rxd <= 1'b1;

            forever begin
                seq_item_port.get_next_item(req);

                if (req.is_glitch) begin
                    vif.rxd <= 1'b0;
                    wait_clks(req.glitch_clks);
                    vif.rxd <= 1'b1;
                    wait_clks(req.post_idle_clks > 0 ? req.post_idle_clks : req.bit_clks);
                end else if (req.is_break) begin
                    vif.rxd <= 1'b0;
                    wait_clks(req.break_clks);
                    vif.rxd <= 1'b1;
                    wait_clks(req.bit_clks);
                end else begin
                    int nbits = 5 + req.data_bits;
                    bit par   = 1'b0;

                    // Start bit
                    vif.rxd <= 1'b0;
                    wait_clks(req.bit_clks);

                    // Data bits (LSB first)
                    for (int i = 0; i < nbits; i++) begin
                        vif.rxd <= req.data[i];
                        par ^= req.data[i];
                        wait_clks(req.bit_clks);
                    end

                    // Optional parity bit
                    if (req.parity_en) begin
                        bit exp_p = req.parity_odd ? ~par : par;
                        vif.rxd <= req.bad_parity ? ~exp_p : exp_p;
                        wait_clks(req.bit_clks);
                    end

                    // Stop bit(s)
                    if (req.bad_stop) begin
                        vif.rxd <= 1'b0;
                        wait_clks(req.bit_clks);
                        vif.rxd <= 1'b1;
                        wait_clks(req.bit_clks);
                    end else begin
                        vif.rxd <= 1'b1;
                        wait_clks(req.bit_clks);
                        if (req.stop_bits) wait_clks(req.bit_clks);
                    end

                    if (req.post_idle_clks > 0) wait_clks(req.post_idle_clks);
                end

                seq_item_port.item_done();
            end
        endtask
    endclass

    class uart_monitor extends uvm_monitor;
        `uvm_component_utils(uart_monitor)
        virtual uart_if vif;
        uart_cfg        cfg;
        uvm_analysis_port #(uart_item) tx_ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            tx_ap = new("tx_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual uart_if)::get(this, "", "uart_vif", vif))
                `uvm_fatal("UART_MON", "Missing uart_vif")
            if (!uvm_config_db#(uart_cfg)::get(this, "", "uart_cfg", cfg))
                `uvm_fatal("UART_MON", "Missing uart_cfg")
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(posedge vif.clk);
                if (!cfg.mon_en) continue;

                if (vif.txd === 1'b0) begin
                    uart_item tr = uart_item::type_id::create("mon_uart_tx");
                    int nbits = 5 + cfg.data_bits;
                    int bc    = cfg.bit_clks;
                    bit par   = 1'b0;
                    logic [7:0] d = 8'd0;
                    bit stop1_ok, stop2_ok;

                    tr.data_bits  = cfg.data_bits;
                    tr.parity_en  = cfg.parity_en;
                    tr.parity_odd = cfg.parity_odd;
                    tr.stop_bits  = cfg.stop_bits;
                    tr.bit_clks   = bc;

                    // Move to mid-start bit
                    repeat (bc / 2) @(posedge vif.clk);
                    if (vif.txd !== 1'b0) continue; // Spurious glitch

                    for (int i = 0; i < nbits; i++) begin
                        repeat (bc) @(posedge vif.clk);
                        d[i] = vif.txd;
                        par ^= vif.txd;
                    end
                    tr.data = d;

                    if (cfg.parity_en) begin
                        bit exp_p = cfg.parity_odd ? ~par : par;
                        repeat (bc) @(posedge vif.clk);
                        tr.mon_par_err = (vif.txd !== exp_p);
                    end

                    repeat (bc) @(posedge vif.clk);
                    stop1_ok = (vif.txd === 1'b1);
                    stop2_ok = 1'b1;
                    if (cfg.stop_bits) begin
                        repeat (bc) @(posedge vif.clk);
                        stop2_ok = (vif.txd === 1'b1);
                    end
                    tr.mon_frm_err = !(stop1_ok && stop2_ok);

                    // Wait out remainder of final stop bit (slightly early to catch back-to-back)
                    repeat (bc / 4) @(posedge vif.clk);
                    tx_ap.write(tr);
                end
            end
        endtask
    endclass

    class uart_agent extends uvm_agent;
        `uvm_component_utils(uart_agent)
        uart_driver                 drv;
        uvm_sequencer #(uart_item)  sqr;
        uart_monitor                mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            drv = uart_driver::type_id::create("drv", this);
            sqr = uvm_sequencer#(uart_item)::type_id::create("sqr", this);
            mon = uart_monitor::type_id::create("mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass
endpackage
