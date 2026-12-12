`timescale 1ns/1ps
// =============================================================================
// Package : serial_uvm_pkg
// Purpose : Layered UVM 1.2 verification environment for serial_subsys_apb_top:
//             - apb_item, apb_driver, apb_monitor, apb_agent
//             - serial_scoreboard (IP_ID check + FIFO payload scoreboarding for
//               UART, SPI Master/Slave, I2C Master/Slave)
//             - serial_cov (functional coverage over all 5 APB slots, protocol
//               reads/writes, and interrupt vector bits)
//             - serial_subsys_test (concurrent multi-peripheral traffic)
// =============================================================================
package serial_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    typedef enum logic [2:0] {
        PERIPH_UART = 3'd0,
        PERIPH_SPIM = 3'd1,
        PERIPH_SPIS = 3'd2,
        PERIPH_I2CM = 3'd3,
        PERIPH_I2CS = 3'd4,
        PERIPH_UNMAP= 3'd5
    } periph_e;

    class apb_item extends uvm_sequence_item;
        `uvm_object_utils(apb_item)

        bit          is_write;
        logic [11:0] addr;
        logic [31:0] wdata;
        logic [31:0] rdata;
        bit          slverr;
        logic [4:0]  irq_vec;

        function new(string name = "apb_item");
            super.new(name);
        endfunction
    endclass

    class apb_driver extends uvm_driver #(apb_item);
        `uvm_component_utils(apb_driver)
        virtual subsys_uvm_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual subsys_uvm_if)::get(this, "", "vif", vif))
                `uvm_fatal("CFG", "apb_driver missing vif")
        endfunction

        task run_phase(uvm_phase phase);
            apb_item req;
            vif.psel    <= 1'b0;
            vif.penable <= 1'b0;
            vif.pwrite  <= 1'b0;
            vif.paddr   <= 12'd0;
            vif.pwdata  <= 32'd0;

            forever begin
                seq_item_port.get_next_item(req);
                while (!vif.rst_n) @(posedge vif.clk);

                @(negedge vif.clk);
                vif.psel    <= 1'b1;
                vif.penable <= 1'b0;
                vif.pwrite  <= req.is_write;
                vif.paddr   <= req.addr;
                vif.pwdata  <= req.wdata;

                @(negedge vif.clk);
                vif.penable <= 1'b1;
                do @(posedge vif.clk); while (!vif.pready);
                #1;
                req.rdata   = vif.prdata;
                req.slverr  = vif.pslverr;
                req.irq_vec = vif.irq_vec;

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
        virtual subsys_uvm_if vif;
        uvm_analysis_port #(apb_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual subsys_uvm_if)::get(this, "", "vif", vif))
                `uvm_fatal("CFG", "apb_monitor missing vif")
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(posedge vif.clk);
                if (vif.rst_n && vif.psel && vif.penable && vif.pready) begin
                    apb_item t = apb_item::type_id::create("mon_apb");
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
        uvm_sequencer #(apb_item) sqr;
        apb_driver                drv;
        apb_monitor               mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = uvm_sequencer#(apb_item)::type_id::create("sqr", this);
            drv = apb_driver::type_id::create("drv", this);
            mon = apb_monitor::type_id::create("mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    class serial_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(serial_scoreboard)
        uvm_analysis_imp #(apb_item, serial_scoreboard) imp;

        logic [7:0] uart_q[$];
        logic [7:0] spim_q[$];
        logic [7:0] spis_q[$];
        logic [7:0] i2c_w_q[$];
        logic [7:0] i2c_r_q[$];

        int verified_txns = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            imp = new("imp", this);
        endfunction

        function void write(apb_item t);
            logic [3:0] slot = t.addr[11:8];
            logic [7:0] off  = t.addr[7:0];

            // Verify unmapped slot/offset generates pslverr
            if (slot > 4'h4 || off > 8'h2C) begin
                if (!t.slverr)
                    `uvm_error("SB_APB", $sformatf("Expected pslverr on unmapped addr 0x%03h", t.addr))
                verified_txns++;
                return;
            end

            if (t.slverr)
                `uvm_error("SB_APB", $sformatf("Unexpected pslverr on valid addr 0x%03h", t.addr))

            // Verify IP_IDs
            if (!t.is_write && off == 8'h00) begin
                logic [31:0] exp_id;
                case (slot)
                    4'h0: exp_id = 32'h5541_0100;
                    4'h1: exp_id = 32'h5350_0100;
                    4'h2: exp_id = 32'h5353_0100;
                    4'h3: exp_id = 32'h4932_0100;
                    4'h4: exp_id = 32'h4953_0100;
                    default: exp_id = 32'd0;
                endcase
                if (t.rdata !== exp_id)
                    `uvm_error("SB_ID", $sformatf("Slot %0d ID mismatch got 0x%08h exp 0x%08h", slot, t.rdata, exp_id))
                verified_txns++;
            end

            // UART data check (looped TX->RX)
            if (slot == 4'h0 && t.is_write && off == 8'h20)
                uart_q.push_back(t.wdata[7:0]);
            if (slot == 4'h0 && !t.is_write && off == 8'h24) begin
                logic [7:0] exp_b = uart_q.pop_front();
                if (t.rdata[7:0] !== exp_b)
                    `uvm_error("SB_UART", $sformatf("UART RX mismatch got 0x%02h exp 0x%02h", t.rdata[7:0], exp_b))
                verified_txns++;
            end

            // SPI cross-check (Master TX -> Slave RX, Slave TX -> Master RX)
            if (slot == 4'h1 && t.is_write && off == 8'h20)
                spis_q.push_back(t.wdata[7:0]);
            if (slot == 4'h2 && t.is_write && off == 8'h20)
                spim_q.push_back(t.wdata[7:0]);
            if (slot == 4'h1 && !t.is_write && off == 8'h24) begin
                logic [7:0] exp_b = spim_q.pop_front();
                if (t.rdata[7:0] !== exp_b)
                    `uvm_error("SB_SPIM", $sformatf("SPIM RX mismatch got 0x%02h exp 0x%02h", t.rdata[7:0], exp_b))
                verified_txns++;
            end
            if (slot == 4'h2 && !t.is_write && off == 8'h24) begin
                logic [7:0] exp_b = spis_q.pop_front();
                if (t.rdata[7:0] !== exp_b)
                    `uvm_error("SB_SPIS", $sformatf("SPIS RX mismatch got 0x%02h exp 0x%02h", t.rdata[7:0], exp_b))
                verified_txns++;
            end

            // I2C cross-check: record pure write payload bytes (cmd_write && !cmd_start)
            if (slot == 4'h3 && t.is_write && off == 8'h20) begin
                if (t.wdata[10] && !t.wdata[8])
                    i2c_w_q.push_back(t.wdata[7:0]);
            end
            if (slot == 4'h4 && t.is_write && off == 8'h20)
                i2c_r_q.push_back(t.wdata[7:0]);
            if (slot == 4'h4 && !t.is_write && off == 8'h24) begin
                logic [7:0] exp_b = i2c_w_q.pop_front();
                if (t.rdata[7:0] !== exp_b)
                    `uvm_error("SB_I2CS", $sformatf("I2CS RX mismatch got 0x%02h exp 0x%02h", t.rdata[7:0], exp_b))
                verified_txns++;
            end
            if (slot == 4'h3 && !t.is_write && off == 8'h24) begin
                logic [7:0] exp_b = i2c_r_q.pop_front();
                if (t.rdata[7:0] !== exp_b)
                    `uvm_error("SB_I2CM", $sformatf("I2CM RX mismatch got 0x%02h exp 0x%02h", t.rdata[7:0], exp_b))
                verified_txns++;
            end
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            if (uart_q.size() != 0 || spim_q.size() != 0 || spis_q.size() != 0 ||
                i2c_w_q.size() != 0 || i2c_r_q.size() != 0)
                `uvm_error("SB", $sformatf("Leftover expected bytes: uart=%0d spim=%0d spis=%0d i2cw=%0d i2cr=%0d",
                    uart_q.size(), spim_q.size(), spis_q.size(), i2c_w_q.size(), i2c_r_q.size()))
            `uvm_info("SB_SUMMARY", $sformatf("Verified %0d subsystem transactions", verified_txns), UVM_LOW)
        endfunction
    endclass

    class serial_cov extends uvm_subscriber #(apb_item);
        `uvm_component_utils(serial_cov)
        logic [2:0] cov_slot;
        bit         cov_wr;
        bit [4:0]   cov_irq;

        covergroup cg_subsys;
            cp_slot: coverpoint cov_slot {
                bins uart  = {0};
                bins spim  = {1};
                bins spis  = {2};
                bins i2cm  = {3};
                bins i2cs  = {4};
                bins unmap = {5};
            }
            cp_rw: coverpoint cov_wr {
                bins rd = {0};
                bins wr = {1};
            }
            cp_irq: coverpoint cov_irq {
                bins none = {0};
                bins all_slots = {31};
                bins partial = {[1:30]};
            }
            cx_slot_rw: cross cp_slot, cp_rw {
                ignore_bins unmap_wr = binsof(cp_slot.unmap) && binsof(cp_rw.wr);
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg_subsys = new();
        endfunction

        function void write(apb_item t);
            cov_slot = (t.addr[11:8] <= 4'h4) ? t.addr[10:8] : 3'd5;
            cov_wr   = t.is_write;
            cov_irq  = t.irq_vec;
            cg_subsys.sample();
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COV", $sformatf("Subsystem APB coverage = %0.2f%%", cg_subsys.get_inst_coverage()), UVM_LOW)
        endfunction
    endclass

    class serial_env extends uvm_env;
        `uvm_component_utils(serial_env)
        apb_agent         agt;
        serial_scoreboard sb;
        serial_cov        cov;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agt = apb_agent::type_id::create("agt", this);
            sb  = serial_scoreboard::type_id::create("sb", this);
            cov = serial_cov::type_id::create("cov", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            agt.mon.ap.connect(sb.imp);
            agt.mon.ap.connect(cov.analysis_export);
        endfunction
    endclass

    class serial_subsys_seq extends uvm_sequence #(apb_item);
        `uvm_object_utils(serial_subsys_seq)
        virtual subsys_uvm_if vif;

        function new(string name = "serial_subsys_seq");
            super.new(name);
        endfunction

        task automatic apb_wr(input logic [11:0] addr, input logic [31:0] data);
            apb_item req = apb_item::type_id::create("wr");
            start_item(req);
            req.is_write = 1'b1;
            req.addr     = addr;
            req.wdata    = data;
            finish_item(req);
        endtask

        task automatic apb_rd(input logic [11:0] addr, output logic [31:0] data);
            apb_item req = apb_item::type_id::create("rd");
            start_item(req);
            req.is_write = 1'b0;
            req.addr     = addr;
            req.wdata    = 32'd0;
            finish_item(req);
            data = req.rdata;
        endtask

        task body();
            logic [31:0] rdat;

            // 1. Discover all 5 IP IDs + probe unmapped slot 0x600 (expect pslverr)
            for (int s = 0; s < 5; s++)
                apb_rd({s[3:0], 8'h00}, rdat);
            apb_rd(12'h600, rdat);

            // 2. Configure & launch all peripherals concurrently
            // UART (slot 0): 8N1, baud_div=1, enable rx_avail IRQ
            apb_wr(12'h008, {11'd0, 1'b0, 1'b0, 1'b0, 2'b11, 16'd1});
            apb_wr(12'h014, 32'h0000_0004);
            apb_wr(12'h004, 32'h0000_0001);

            // SPI Slave (slot 2) & Master (slot 1): CPOL=1, CPHA=1, cs_hold=1, sclk_div=5
            apb_wr(12'h208, {13'd0, 1'b0, 1'b1, 1'b1, 16'h00FF});
            apb_wr(12'h214, 32'h0000_0004);
            apb_wr(12'h204, 32'h0000_0001);
            apb_wr(12'h108, {10'd0, 3'd0, 1'b0, 1'b1, 1'b1, 16'd5});
            apb_wr(12'h114, 32'h0000_0004);
            apb_wr(12'h104, 32'h0000_0021);

            // I2C Slave (slot 4, addr 0x3A) & Master (slot 3, prescale=12)
            apb_wr(12'h408, 32'h0000_003A);
            apb_wr(12'h414, 32'h0000_0004);
            apb_wr(12'h404, 32'h0000_0021);
            apb_wr(12'h308, 32'd12);
            apb_wr(12'h314, 32'h0000_0004);
            apb_wr(12'h304, 32'h0000_0021);

            // Push 6 bytes into UART, 4 bytes into SPI Master & Slave, and I2C ReSTART sequence
            for (int i = 0; i < 6; i++)
                apb_wr(12'h020, 32'h0000_0040 + i);

            for (int i = 0; i < 4; i++) begin
                apb_wr(12'h220, 32'h0000_00B0 + i);
                apb_wr(12'h120, 32'h0000_0070 + i);
            end

            // I2C TX bytes for Slave->Master readback
            apb_wr(12'h420, 32'h0000_00E1);
            apb_wr(12'h420, 32'h0000_00E2);
            // I2C Master: START+WR(addr=0x3A,W), WR(0x55), WR(0xAA), ReSTART+WR(0x3A,R), RD, RD+NACK+STOP
            apb_wr(12'h320, 32'h0574); // START | WRITE | 0x74 (0x3A<<1|0)
            apb_wr(12'h320, 32'h0455); // WRITE 0x55
            apb_wr(12'h320, 32'h04AA); // WRITE 0xAA
            apb_wr(12'h320, 32'h0575); // ReSTART | WRITE | 0x75 (0x3A<<1|1)
            apb_wr(12'h320, 32'h0200); // READ + ACK
            apb_wr(12'h320, 32'h1A00); // READ + NACK + STOP

            // Wait for all three serial buses to finish
            begin
                int cyc = 0;
                bit all_done = 1'b0;
                do begin
                    logic [31:0] u_l, sm_l, ss_l, im_l, is_l;
                    repeat (50) @(posedge vif.clk);
                    cyc += 50;
                    apb_rd(12'h01C, u_l);
                    apb_rd(12'h11C, sm_l);
                    apb_rd(12'h21C, ss_l);
                    apb_rd(12'h31C, im_l);
                    apb_rd(12'h41C, is_l);
                    all_done = (u_l[15:0]  == 16'd6) &&
                               (sm_l[15:0] == 16'd4) &&
                               (ss_l[15:0] == 16'd4) &&
                               (im_l[15:0] == 16'd2) &&
                               (is_l[15:0] == 16'd2);
                end while (!all_done && cyc < 50000);
                if (!all_done)
                    `uvm_error("SEQ", "Timeout waiting for concurrent subsystem traffic")
            end

            // Verify unified interrupt vector asserted for all 5 peripherals
            if (vif.irq_vec !== 5'b11111 || !vif.irq_any)
                `uvm_error("SEQ", $sformatf("Expected all 5 irq_vec bits asserted, got %5b", vif.irq_vec))

            // Drain RX FIFOs (scoreboard verifies every byte)
            for (int i = 0; i < 6; i++) apb_rd(12'h024, rdat);
            for (int i = 0; i < 4; i++) apb_rd(12'h124, rdat);
            for (int i = 0; i < 4; i++) apb_rd(12'h224, rdat);
            for (int i = 0; i < 2; i++) apb_rd(12'h324, rdat);
            for (int i = 0; i < 2; i++) apb_rd(12'h424, rdat);

            // Verify all IRQs clear once RX FIFOs empty
            repeat (4) @(posedge vif.clk);
            if (vif.irq_vec !== 5'b00000 || vif.irq_any)
                `uvm_error("SEQ", $sformatf("Expected all irq_vec bits cleared after drain, got %5b", vif.irq_vec))
        endtask
    endclass

    class serial_subsys_test extends uvm_test;
        `uvm_component_utils(serial_subsys_test)
        serial_env            env;
        virtual subsys_uvm_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual subsys_uvm_if)::get(this, "", "vif", vif))
                `uvm_fatal("CFG", "serial_subsys_test missing vif")
            env = serial_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            serial_subsys_seq seq;
            phase.raise_objection(this);
            vif.rst_n <= 1'b0;
            repeat (10) @(posedge vif.clk);
            vif.rst_n <= 1'b1;
            repeat (10) @(posedge vif.clk);

            seq = serial_subsys_seq::type_id::create("seq");
            seq.vif = vif;
            seq.start(env.agt.sqr);

            repeat (10) @(posedge vif.clk);
            phase.drop_objection(this);
        endtask

        function void final_phase(uvm_phase phase);
            uvm_report_server srv;
            srv = uvm_report_server::get_server();
            if (srv.get_severity_count(UVM_ERROR) == 0 &&
                srv.get_severity_count(UVM_FATAL) == 0 && env.sb.verified_txns > 0)
                `uvm_info("PASS", "serial_subsys_test PASSED", UVM_LOW)
        endfunction
    endclass
endpackage
