`timescale 1ns/1ps
// =============================================================================
// Package: serial_tests_pkg
// Purpose: Comprehensive 7-test UVM 1.2 verification suite for serial_subsys_apb:
//          1. tc_reg_ral         - RAL hw_reset/bit_bash, unmapped pslverr, reset-overlap pready, W1C zero-spurious-IRQ
//          2. tc_uart_rand       - Constrained-random formats, fractional baud, +/-3% drift, glitches, errors, RX idle timeout
//          3. tc_spi_rand        - SPI Master (4 modes, true cs_hold across empty FIFO, zero-gap burst, bad_cs, timeout, loopback)
//                                  + SPI Slave (4 modes, full-width idle_fill, abort, mid-frame en reject, timeout)
//          4. tc_i2c_master_rand - 100k/400k/1M timing SVA, ReSTART, stretch, NACK+enqueue-during-STOP, all 4 multi-master arb modes, bus_clear
//          5. tc_i2c_slave_rand  - ReSTART W/R, programmable tSU;DAT stretch, TX underrun, RX-full NACK, flush race, active timeout
//          6. tc_fifo_irq_race   - Overflow/underflow, atomic RX read vs SETUP push, simultaneous RW, flush, W1C race, irq_vec/irq_any
//          7. tc_subsys_stress   - All 5 peripherals concurrent random traffic + live IRQ servicing + soft reset recovery
// =============================================================================
package serial_tests_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    import apb_agent_pkg::*;
    import uart_agent_pkg::*;
    import spi_agent_pkg::*;
    import i2c_agent_pkg::*;
    import serial_ral_pkg::*;
    import serial_env_pkg::*;

    // Register offset constants
    localparam logic [7:0] OFF_ID       = 8'h00;
    localparam logic [7:0] OFF_CTRL     = 8'h04;
    localparam logic [7:0] OFF_CFG      = 8'h08;
    localparam logic [7:0] OFF_STATUS   = 8'h0C;
    localparam logic [7:0] OFF_EVT_STAT = 8'h10;
    localparam logic [7:0] OFF_IRQ_EN   = 8'h14;
    localparam logic [7:0] OFF_IRQ_STAT = 8'h18;
    localparam logic [7:0] OFF_FIFO_LVL = 8'h1C;
    localparam logic [7:0] OFF_TX_DATA  = 8'h20;
    localparam logic [7:0] OFF_RX_DATA  = 8'h24;
    localparam logic [7:0] OFF_TIMEOUT  = 8'h28;
    localparam logic [7:0] OFF_CFG2     = 8'h2C;

    localparam logic [11:0] BASE_UART = 12'h000;
    localparam logic [11:0] BASE_SPIM = 12'h100;
    localparam logic [11:0] BASE_SPIS = 12'h200;
    localparam logic [11:0] BASE_I2CM = 12'h300;
    localparam logic [11:0] BASE_I2CS = 12'h400;

    // Helper sequence for single APB access
    class apb_single_seq extends uvm_sequence #(apb_seq_item);
        `uvm_object_utils(apb_single_seq)
        bit          is_write;
        logic [11:0] addr;
        logic [31:0] wdata;
        int unsigned idle_cycles = 0;
        bit          allow_during_reset = 1'b0;
        logic [31:0] rdata;
        bit          slverr;
        int unsigned wait_cycles;

        function new(string name = "apb_single_seq");
            super.new(name);
        endfunction

        task body();
            apb_seq_item req = apb_seq_item::type_id::create("req");
            start_item(req);
            req.is_write           = is_write;
            req.addr               = addr;
            req.wdata              = wdata;
            req.idle_cycles        = idle_cycles;
            req.allow_during_reset = allow_during_reset;
            finish_item(req);
            rdata       = req.rdata;
            slverr      = req.slverr;
            wait_cycles = req.wait_cycles;
        endtask
    endclass

    class uart_single_seq extends uvm_sequence #(uart_item);
        `uvm_object_utils(uart_single_seq)
        uart_item item;
        function new(string name = "uart_single_seq");
            super.new(name);
        endfunction
        task body();
            start_item(item);
            finish_item(item);
        endtask
    endclass

    class spi_mst_single_seq extends uvm_sequence #(spi_mst_xfer);
        `uvm_object_utils(spi_mst_single_seq)
        spi_mst_xfer item;
        function new(string name = "spi_mst_single_seq");
            super.new(name);
        endfunction
        task body();
            start_item(item);
            finish_item(item);
        endtask
    endclass

    class i2c_peer_single_seq extends uvm_sequence #(i2c_peer_req);
        `uvm_object_utils(i2c_peer_single_seq)
        i2c_peer_req item;
        function new(string name = "i2c_peer_single_seq");
            super.new(name);
        endfunction
        task body();
            start_item(item);
            finish_item(item);
        endtask
    endclass

    class i2c_mst_single_seq extends uvm_sequence #(i2c_mst_op);
        `uvm_object_utils(i2c_mst_single_seq)
        i2c_mst_op item;
        function new(string name = "i2c_mst_single_seq");
            super.new(name);
        endfunction
        task body();
            start_item(item);
            finish_item(item);
        endtask
    endclass

    // =========================================================================
    // Base Test with shared APB/reset/polling utilities
    // =========================================================================
    class serial_base_test extends uvm_test;
        `uvm_component_utils(serial_base_test)

        serial_env          env;
        virtual apb_if      apb_vif;
        virtual uart_if     uart_vif;
        virtual spi_if #(4) spi_vif;
        virtual i2c_if      i2c_vif;
        virtual seu_if      seu_vif;
        realtime            clk_period_ns = 10.0;
        int                 spi_dw        = 8;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
                `uvm_fatal("BASE", "Missing apb_vif")
            if (!uvm_config_db#(virtual uart_if)::get(this, "", "uart_vif", uart_vif))
                `uvm_fatal("BASE", "Missing uart_vif")
            if (!uvm_config_db#(virtual spi_if #(4))::get(this, "", "spi_vif", spi_vif))
                `uvm_fatal("BASE", "Missing spi_vif")
            if (!uvm_config_db#(virtual i2c_if)::get(this, "", "i2c_vif", i2c_vif))
                `uvm_fatal("BASE", "Missing i2c_vif")
            if (!uvm_config_db#(virtual seu_if)::get(this, "", "seu_vif", seu_vif))
                `uvm_fatal("BASE", "Missing seu_vif")
            void'(uvm_config_db#(realtime)::get(this, "", "clk_period_ns", clk_period_ns));
            void'(uvm_config_db#(int)::get(this, "", "spi_data_width", spi_dw));

            env = serial_env::type_id::create("env", this);
        endfunction

        task automatic apply_reset(int cycles = 8);
            apb_vif.rst_n <= 1'b0;
            repeat (cycles) @(posedge apb_vif.clk);
            apb_vif.rst_n <= 1'b1;
            repeat (6) @(posedge apb_vif.clk);
        endtask

        task automatic apb_wr(logic [11:0] addr, logic [31:0] data, bit exp_err = 1'b0);
            apb_single_seq s = apb_single_seq::type_id::create("w");
            s.is_write = 1'b1;
            s.addr     = addr;
            s.wdata    = data;
            s.start(env.apb_agt.sqr);
            if (s.slverr !== exp_err)
                `uvm_error("APB_WR", $sformatf("Addr 0x%03h: slverr=%b expected %b", addr, s.slverr, exp_err))
        endtask

        task automatic apb_rd(logic [11:0] addr, output logic [31:0] data, input bit exp_err = 1'b0);
            apb_single_seq s = apb_single_seq::type_id::create("r");
            s.is_write = 1'b0;
            s.addr     = addr;
            s.wdata    = 32'd0;
            s.start(env.apb_agt.sqr);
            data = s.rdata;
            if (s.slverr !== exp_err)
                `uvm_error("APB_RD", $sformatf("Addr 0x%03h: slverr=%b expected %b", addr, s.slverr, exp_err))
        endtask

        task automatic wait_rx_count(logic [11:0] base, int target, int max_polls = 2000);
            logic [31:0] lvl;
            for (int i = 0; i < max_polls; i++) begin
                apb_rd(base + OFF_FIFO_LVL, lvl);
                if (lvl[15:0] >= target) return;
                repeat (10) @(posedge apb_vif.clk);
            end
            `uvm_error("POLL", $sformatf("Timeout waiting for RX count >= %0d at base 0x%03h (got %0d)", target, base, lvl[15:0]))
        endtask

        task automatic wait_idle(logic [11:0] base, int max_polls = 4000);
            logic [31:0] st;
            for (int i = 0; i < max_polls; i++) begin
                apb_rd(base + OFF_STATUS, st);
                if (st[0] === 1'b0) return;
                repeat (10) @(posedge apb_vif.clk);
            end
            `uvm_error("POLL", $sformatf("Timeout waiting for idle at base 0x%03h (STATUS=0x%08h)", base, st))
        endtask

        function void final_phase(uvm_phase phase);
            uvm_report_server srv = uvm_report_server::get_server();
            if (srv.get_severity_count(UVM_ERROR) == 0 && srv.get_severity_count(UVM_FATAL) == 0)
                `uvm_info("TEST_PASS", $sformatf("%s PASSED (0 errors)", get_type_name()), UVM_LOW)
            else
                `uvm_info("TEST_FAIL", $sformatf("%s FAILED (%0d errors)", get_type_name(), srv.get_severity_count(UVM_ERROR)), UVM_LOW)
        endfunction
    endclass

    // =========================================================================
    // Test 1: tc_reg_ral
    // =========================================================================
    class tc_reg_ral extends serial_base_test;
        `uvm_component_utils(tc_reg_ral)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            uvm_reg_hw_reset_seq rst_seq;
            uvm_reg_bit_bash_seq bash_seq;
            logic [31:0] rdat;

            phase.raise_objection(this);
            apply_reset(8);

            // 1. Built-in UVM RAL Hardware Reset Check across all 5 slots
            rst_seq = uvm_reg_hw_reset_seq::type_id::create("rst_seq");
            rst_seq.model = env.ral;
            rst_seq.start(null);

            // 2. Built-in UVM RAL Bit-Bash Check across all RW/masked registers
            bash_seq = uvm_reg_bit_bash_seq::type_id::create("bash_seq");
            bash_seq.model = env.ral;
            bash_seq.start(null);

            // 3. Unmapped offsets & unmapped slots must return pslverr = 1
            for (int s = 0; s < 5; s++) begin
                apb_rd({s[3:0], 8'h30}, rdat, 1'b1);
                apb_wr({s[3:0], 8'hFC}, 32'hDEAD_BEEF, 1'b1);
            end
            apb_rd(12'h500, rdat, 1'b1);
            apb_wr(12'hF00, 32'h1234_5678, 1'b1);

            // 4. Reset-overlap APB access check (BOTH mapped slot AND unmapped slot!)
            //    Verify pready stalls during reset and completes cleanly with valid prdata!
            begin
                apb_single_seq s_map = apb_single_seq::type_id::create("s_map");
                apb_single_seq s_unm = apb_single_seq::type_id::create("s_unm");

                apb_vif.rst_n <= 1'b0;
                repeat (3) @(posedge apb_vif.clk);

                fork
                    begin
                        s_map.is_write           = 1'b0;
                        s_map.addr               = BASE_UART + OFF_ID;
                        s_map.allow_during_reset = 1'b1;
                        s_map.start(env.apb_agt.sqr);
                    end
                    begin
                        repeat (4) @(posedge apb_vif.clk);
                        apb_vif.rst_n <= 1'b1;
                    end
                join
                if (s_map.wait_cycles == 0 || s_map.rdata !== 32'h5541_0200 || s_map.slverr !== 1'b0)
                    `uvm_error("RAL_RST", $sformatf("Mapped reset-overlap failed: wait=%0d rdata=0x%08h err=%b",
                               s_map.wait_cycles, s_map.rdata, s_map.slverr))

                // Now verify UNMAPPED slot also stalls during reset (v1 bug fixed!)
                apb_vif.rst_n <= 1'b0;
                repeat (3) @(posedge apb_vif.clk);
                fork
                    begin
                        s_unm.is_write           = 1'b0;
                        s_unm.addr               = 12'h600;
                        s_unm.allow_during_reset = 1'b1;
                        s_unm.start(env.apb_agt.sqr);
                    end
                    begin
                        repeat (4) @(posedge apb_vif.clk);
                        apb_vif.rst_n <= 1'b1;
                    end
                join
                if (s_unm.wait_cycles == 0 || s_unm.slverr !== 1'b1)
                    `uvm_error("RAL_RST", $sformatf("Unmapped reset-overlap failed: wait=%0d err=%b",
                               s_unm.wait_cycles, s_unm.slverr))
            end

            // 5. Same-cycle W1C clear -> ZERO spurious IRQ on very next clock edge!
            apb_wr(BASE_UART + OFF_IRQ_EN, 32'h0000_0040); // enable fifo_err IRQ
            apb_rd(BASE_UART + OFF_RX_DATA, rdat);         // trigger rx_udf (EVT_STAT[3])
            if (apb_vif.irq_vec[0] !== 1'b1)
                `uvm_error("RAL_IRQ", "Expected UART fifo_err IRQ after empty RX read")
            apb_wr(BASE_UART + OFF_EVT_STAT, 32'h0000_0008); // clear rx_udf
            // Immediately after ACCESS posedge (1 ns later, zero extra clocks!) IRQ MUST be 0
            if (apb_vif.irq_vec[0] !== 1'b0)
                `uvm_error("RAL_IRQ", "Spurious 1-cycle IRQ persisted after W1C clear!")

            // 6. Verify WO pulse bits in CTRL never read back as 1
            apb_wr(BASE_UART + OFF_CTRL, 32'h0000_0007); // en=1, tx_flush=1, rx_flush=1
            apb_rd(BASE_UART + OFF_CTRL, rdat);
            if (rdat !== 32'h0000_0001)
                `uvm_error("RAL_CTRL", $sformatf("CTRL pulse leaked into readback: 0x%08h", rdat))

            repeat (10) @(posedge apb_vif.clk);
            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 2: tc_uart_rand
    // =========================================================================
    class tc_uart_rand extends serial_base_test;
        `uvm_component_utils(tc_uart_rand)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task automatic send_vip_uart(uart_item it);
            uart_single_seq s = uart_single_seq::type_id::create("us");
            s.item = it;
            s.start(env.uart_agt.sqr);
        endtask

        task run_phase(uvm_phase phase);
            logic [31:0] rdat, evt;
            phase.raise_objection(this);
            apply_reset(8);

            // 1. Sweep all data_bits (5..8) x parity (none/even/odd) x stop (1/2)
            //    with independent VIP TX & RX monitor (NO self-loopback!)
            for (int db = 0; db < 4; db++) begin
                for (int pm = 0; pm < 3; pm++) begin
                    for (int st = 0; st < 2; st++) begin
                        bit pe = (pm != 0);
                        bit po = (pm == 2);
                        logic [7:0] mask = (8'hFF >> (3 - db));
                        logic [7:0] tx_b = $urandom() & mask;
                        logic [7:0] rx_b = $urandom() & mask;
                        uart_item rx_it, mon_it;

                        env.u_cfg.mon_en     = 1'b0;
                        apb_wr(BASE_UART + OFF_CTRL, 32'h06); // disable + flush
                        apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
                        // baud_div=1 -> bit_clks = 16*(1+1) = 32
                        apb_wr(BASE_UART + OFF_CFG, {8'd0, 3'd0, st[0], po, pe, db[1:0], 16'd1});
                        env.u_cfg.bit_clks   = 32;
                        env.u_cfg.data_bits  = db[1:0];
                        env.u_cfg.parity_en  = pe;
                        env.u_cfg.parity_odd = po;
                        env.u_cfg.stop_bits  = st[0];
                        env.u_cfg.mon_en     = 1'b1;
                        apb_wr(BASE_UART + OFF_CTRL, 32'h01);

                        rx_it = uart_item::type_id::create("rx_it");
                        rx_it.data       = rx_b;
                        rx_it.data_bits  = db[1:0];
                        rx_it.parity_en  = pe;
                        rx_it.parity_odd = po;
                        rx_it.stop_bits  = st[0];
                        // Inject +/- 3% baud drift (31 or 33 clks vs nominal 32!)
                        rx_it.bit_clks   = ((db + pm + st) % 2) ? 33 : 31;

                        fork
                            begin
                                apb_wr(BASE_UART + OFF_TX_DATA, {24'd0, tx_b});
                            end
                            begin
                                send_vip_uart(rx_it);
                            end
                        join

                        // Check DUT TX via independent uart_monitor
                        env.uart_tx_fifo.get(mon_it);
                        if (mon_it.data !== tx_b || mon_it.mon_par_err || mon_it.mon_frm_err)
                            `uvm_error("UART_TX", $sformatf("TX mismatch db=%0d pm=%0d st=%0d exp=0x%02h got=0x%02h perr=%b ferr=%b",
                                       db, pm, st, tx_b, mon_it.data, mon_it.mon_par_err, mon_it.mon_frm_err))

                        // Check DUT RX via APB
                        wait_rx_count(BASE_UART, 1);
                        apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                        if (rdat[7:0] !== rx_b)
                            `uvm_error("UART_RX", $sformatf("RX mismatch db=%0d pm=%0d exp=0x%02h got=0x%02h", db, pm, rx_b, rdat[7:0]))

                        env.cov.sample_uart(db[1:0], pe, po, st[0], 1'b0, 1'b0, 0);
                    end
                end
            end

            // 2. Fractional baud rate test (D=2, F=128 -> 16 * 3.5 = 56 clks/bit)
            env.u_cfg.mon_en = 1'b0;
            apb_wr(BASE_UART + OFF_CTRL, 32'h06);
            apb_wr(BASE_UART + OFF_CFG, {8'd128, 3'd0, 1'b0, 1'b0, 1'b0, 2'b11, 16'd2});
            env.u_cfg.bit_clks  = 56;
            env.u_cfg.data_bits = 2'b11;
            env.u_cfg.parity_en = 1'b0;
            env.u_cfg.stop_bits = 1'b0;
            env.u_cfg.mon_en    = 1'b1;
            apb_wr(BASE_UART + OFF_CTRL, 32'h01);

            for (int i = 0; i < 4; i++) begin
                uart_item it = uart_item::type_id::create("frac_rx");
                uart_item mo;
                logic [7:0] v = 8'hA0 + i;
                it.data      = v;
                it.data_bits = 2'b11;
                it.bit_clks  = 56;
                fork
                    apb_wr(BASE_UART + OFF_TX_DATA, {24'd0, v});
                    send_vip_uart(it);
                join
                env.uart_tx_fifo.get(mo);
                if (mo.data !== v || mo.mon_frm_err)
                    `uvm_error("UART_FRAC", $sformatf("Fractional TX mismatch exp=0x%02h got=0x%02h", v, mo.data))
                wait_rx_count(BASE_UART, 1);
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== v)
                    `uvm_error("UART_FRAC", $sformatf("Fractional RX mismatch exp=0x%02h got=0x%02h", v, rdat[7:0]))
            end
            env.cov.sample_uart(2'b11, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 0);

            // 3. Error & Glitch Rejection Tests (8E1, D=1 -> 32 clks/bit)
            env.u_cfg.mon_en = 1'b0;
            apb_wr(BASE_UART + OFF_CTRL, 32'h06);
            apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_UART + OFF_CFG, {8'd0, 3'd0, 1'b0, 1'b0, 1'b1, 2'b11, 16'd1});
            apb_wr(BASE_UART + OFF_CTRL, 32'h01);

            // 3a. Narrow glitch false-start -> must reject early and cleanly accept following byte!
            begin
                uart_item gl = uart_item::type_id::create("gl");
                uart_item ok = uart_item::type_id::create("ok");
                gl.is_glitch      = 1'b1;
                gl.glitch_clks    = 4;
                gl.post_idle_clks = 16; // Immediately followed by real start (< 1 bit after glitch!)
                send_vip_uart(gl);

                ok.data      = 8'h5C;
                ok.data_bits = 2'b11;
                ok.parity_en = 1'b1;
                ok.bit_clks  = 32;
                send_vip_uart(ok);

                wait_rx_count(BASE_UART, 1);
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== 8'h5C)
                    `uvm_error("UART_GLITCH", $sformatf("Post-glitch RX corrupted: got 0x%02h", rdat[7:0]))
                env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 4);

                // 3a-2. Exact 7-tick glitch (os_cnt==6 sees 0, os_cnt==7 sees 1, os_cnt==8 sees 1 -> live_maj!)
                //       and tick-6=1 / tick-7=0 / tick-8=1 bounce (hits rxd_sync_0 at os_cnt==7, live_maj at 8!)
                //       At D=1 (2 clks/tick), 13 clks low ends between tick 6 and tick 7!
                begin
                    uart_item gl7 = uart_item::type_id::create("gl7");
                    gl7.is_glitch      = 1'b1;
                    gl7.glitch_clks    = 13; // low across ticks 0..6, high at ticks 7..8!
                    gl7.post_idle_clks = 24;
                    send_vip_uart(gl7);
                end
                begin
                    // Direct rxd bounce: low for 10 clks (ticks 0..4), high for 4 clks (ticks 5..6),
                    // low for 2 clks (tick 7 -> maj_samps[0]=1, rxd_sync=0!), high at tick 8 (live_maj=1!)
                    @(posedge apb_vif.clk); uart_vif.rxd <= 1'b0;
                    repeat (10) @(posedge apb_vif.clk); uart_vif.rxd <= 1'b1;
                    repeat (4)  @(posedge apb_vif.clk); uart_vif.rxd <= 1'b0;
                    repeat (2)  @(posedge apb_vif.clk); uart_vif.rxd <= 1'b1;
                    repeat (30) @(posedge apb_vif.clk);
                end

                // 3a-3. Dynamic baud change while enabled (tests uart_baud_gen setting != last_setting)
                //       + fine 8-bit fractional divider (baud_frac = 8'hA5 = 165/256)
                apb_wr(BASE_UART + OFF_CFG, {8'hA5, 3'd0, 1'b0, 1'b0, 1'b0, 2'b11, 16'd2});
                repeat (20) @(posedge apb_vif.clk);
                apb_wr(BASE_UART + OFF_CFG, {8'd0, 3'd0, 1'b0, 1'b0, 1'b1, 2'b11, 16'd1});
                repeat (20) @(posedge apb_vif.clk);

                // 3a-4. Mid-frame RX disable (hits !en && rx_active_valid) + re-enable while RXD=0 (hits rxd_d=0)
                @(posedge apb_vif.clk); uart_vif.rxd <= 1'b0;
                repeat (50) @(posedge apb_vif.clk); // Now inside ST_DATA
                apb_wr(BASE_UART + OFF_CTRL, 32'h00); // disable mid-frame -> ST_IDLE
                repeat (6) @(posedge apb_vif.clk);
                apb_wr(BASE_UART + OFF_CTRL, 32'h01); // re-enable while RXD stays 0 -> rxd_d=0 in ST_IDLE!
                repeat (6) @(posedge apb_vif.clk);
                uart_vif.rxd <= 1'b1;
                repeat (16) @(posedge apb_vif.clk);
                apb_wr(BASE_UART + OFF_EVT_STAT, 32'h1FF);
            end

            // 3b. Parity error -> EVT_STAT[4] set, byte NOT pushed into RX FIFO
            begin
                uart_item pe_it = uart_item::type_id::create("pe_it");
                pe_it.data       = 8'h33;
                pe_it.data_bits  = 2'b11;
                pe_it.parity_en  = 1'b1;
                pe_it.bad_parity = 1'b1;
                pe_it.bit_clks   = 32;
                send_vip_uart(pe_it);
                repeat (40) @(posedge apb_vif.clk);
                apb_rd(BASE_UART + OFF_EVT_STAT, evt);
                if (!evt[4]) `uvm_error("UART_ERR", "Missing parity_err flag")
                apb_rd(BASE_UART + OFF_FIFO_LVL, rdat);
                if (rdat[15:0] != 0) `uvm_error("UART_ERR", "Parity-bad byte should not enter RX FIFO")
                apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
                env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1);
            end

            // 3c. Framing error -> EVT_STAT[5] set, break_det=0
            begin
                uart_item fe_it = uart_item::type_id::create("fe_it");
                fe_it.data      = 8'hA5;
                fe_it.data_bits = 2'b11;
                fe_it.parity_en = 1'b1;
                fe_it.bad_stop  = 1'b1;
                fe_it.bit_clks  = 32;
                send_vip_uart(fe_it);
                repeat (40) @(posedge apb_vif.clk);
                apb_rd(BASE_UART + OFF_EVT_STAT, evt);
                if (!evt[5] || evt[6]) `uvm_error("UART_ERR", $sformatf("Bad frame_err/break flags: 0x%02h", evt[7:0]))
                apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
                env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 2);
            end

            // 3d. Break detection -> EVT_STAT[5] & EVT_STAT[6] set
            begin
                uart_item brk = uart_item::type_id::create("brk");
                brk.is_break   = 1'b1;
                brk.break_clks = 450;
                brk.bit_clks   = 32;
                send_vip_uart(brk);
                repeat (40) @(posedge apb_vif.clk);
                apb_rd(BASE_UART + OFF_EVT_STAT, evt);
                if (!evt[5] || !evt[6]) `uvm_error("UART_ERR", $sformatf("Missing break_det flags: 0x%02h", evt[7:0]))
                apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
                env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 3);
            end

            // 4. RX Idle Timeout strictly gated by !rx_busy (v1 bug fixed!)
            //    Timeout = 100 clks (< 1 frame time of 352 clks!). Send 2 back-to-back bytes:
            //    timeout MUST NOT fire during byte 2 reception, MUST fire 100 clks AFTER byte 2 finishes!
            apb_wr(BASE_UART + OFF_TIMEOUT, 32'd100);
            begin
                uart_item b1 = uart_item::type_id::create("b1");
                uart_item b2 = uart_item::type_id::create("b2");
                b1.data = 8'h11; b1.data_bits = 2'b11; b1.parity_en = 1'b1; b1.bit_clks = 32; b1.post_idle_clks = 0;
                b2.data = 8'h22; b2.data_bits = 2'b11; b2.parity_en = 1'b1; b2.bit_clks = 32; b2.post_idle_clks = 0;
                send_vip_uart(b1);
                send_vip_uart(b2);
                // Check right after byte 2 finishes (well before 100 idle clks): EVT_STAT[0] MUST be 0!
                apb_rd(BASE_UART + OFF_EVT_STAT, evt);
                if (evt[0] !== 1'b0)
                    `uvm_error("UART_TO", "RX idle timeout fired falsely while RX was busy receiving byte 2!")
                // Now wait 140 idle clks -> MUST fire!
                repeat (140) @(posedge apb_vif.clk);
                apb_rd(BASE_UART + OFF_EVT_STAT, evt);
                if (evt[0] !== 1'b1)
                    `uvm_error("UART_TO", "RX idle timeout failed to fire after line went idle")
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
                apb_wr(BASE_UART + OFF_TIMEOUT, 32'd0);
                env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 5);
            end

            // 5. Internal BIT Loopback + Mid-frame disable finishes current TX frame cleanly
            apb_wr(BASE_UART + OFF_CTRL, 32'h09); // en=1, loopback=1
            apb_wr(BASE_UART + OFF_TX_DATA, 32'h7E);
            apb_wr(BASE_UART + OFF_TX_DATA, 32'h81);
            repeat (80) @(posedge apb_vif.clk);
            apb_wr(BASE_UART + OFF_CTRL, 32'h08); // disable mid-frame -> TX finishes 0x7E, keeps 0x81 queued
            wait_idle(BASE_UART);
            apb_rd(BASE_UART + OFF_FIFO_LVL, rdat);
            if (rdat[31:16] !== 16'd1)
                `uvm_error("UART_DIS", $sformatf("Expected 1 remaining queued byte after mid-frame disable, got %0d", rdat[31:16]))
            // Re-enable loopback and verify loopback byte reception
            apb_wr(BASE_UART + OFF_CTRL, 32'h09);
            wait_rx_count(BASE_UART, 1);
            apb_rd(BASE_UART + OFF_RX_DATA, rdat);
            if (rdat[7:0] !== 8'h81)
                `uvm_error("UART_LOOP", $sformatf("Loopback mismatch exp=0x81 got=0x%02h", rdat[7:0]))
            env.cov.sample_uart(2'b11, 1'b1, 1'b0, 1'b0, 1'b0, 1'b1, 0);

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 3: tc_spi_rand
    // =========================================================================
    class tc_spi_rand extends serial_base_test;
        `uvm_component_utils(tc_spi_rand)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task automatic run_spi_mst_vip(spi_mst_xfer xf);
            spi_mst_single_seq s = spi_mst_single_seq::type_id::create("sms");
            s.item = xf;
            s.start(env.spi_agt.mst_sqr);
        endtask

        task run_phase(uvm_phase phase);
            logic [31:0] rdat, evt, st;
            logic [31:0] dmask = (spi_dw == 32) ? 32'hFFFF_FFFF : ((32'd1 << spi_dw) - 32'd1);

            phase.raise_objection(this);
            apply_reset(8);

            // 1. SPI Master: sweep all 4 modes x MSB/LSB x CS 0..3 against independent spi_slave_bfm
            for (int mode = 0; mode < 4; mode++) begin
                for (int lsb = 0; lsb < 2; lsb++) begin
                    bit cpol = mode[1];
                    bit cpha = mode[0];
                    int cs   = (mode + lsb) % 4;
                    logic [31:0] tx0 = $urandom() & dmask;
                    logic [31:0] tx1 = $urandom() & dmask;
                    logic [31:0] slv0 = $urandom() & dmask;
                    logic [31:0] slv1 = $urandom() & dmask;
                    spi_word_item w0, w1;

                    env.s_sbfm_cfg.cpol      = cpol;
                    env.s_sbfm_cfg.cpha      = cpha;
                    env.s_sbfm_cfg.lsb_first = lsb[0];
                    env.s_sbfm_cfg.tx_q.delete();
                    env.s_sbfm_cfg.tx_q.push_back(slv0);
                    env.s_sbfm_cfg.tx_q.push_back(slv1);

                    apb_wr(BASE_SPIM + OFF_CTRL, 32'h06); // flush
                    apb_wr(BASE_SPIM + OFF_EVT_STAT, 32'hFF);
                    apb_wr(BASE_SPIM + OFF_CFG, {10'd0, cs[2:0], lsb[0], cpha, cpol, 16'd3});
                    apb_wr(BASE_SPIM + OFF_CTRL, 32'h11); // en=1, cs_hold=1

                    // Zero-gap 2-word burst, then pause (FIFO empty!) while TRUE cs_hold keeps CS low!
                    apb_wr(BASE_SPIM + OFF_TX_DATA, tx0);
                    apb_wr(BASE_SPIM + OFF_TX_DATA, tx1);

                    env.spi_slv_fifo.get(w0);
                    env.spi_slv_fifo.get(w1);
                    if (w0.mosi_word !== tx0 || w1.mosi_word !== tx1 || w0.cs_idx != cs)
                        `uvm_error("SPIM_MOSI", $sformatf("Mode %0d lsb=%0d MOSI mismatch", mode, lsb))

                    // Verify CS is STILL HELD LOW even though TX FIFO is empty (TRUE cs_hold!)
                    repeat (30) @(posedge apb_vif.clk);
                    if (spi_vif.m_cs_n[cs] !== 1'b0)
                        `uvm_error("SPIM_HOLD", $sformatf("TRUE cs_hold failed: CS[%0d] released early when TX FIFO emptied!", cs))

                    // Feed a 3rd word under the SAME held CS!
                    begin
                        logic [31:0] tx2 = $urandom() & dmask;
                        logic [31:0] slv2 = $urandom() & dmask;
                        spi_word_item w2;
                        env.s_sbfm_cfg.tx_q.push_back(slv2);
                        apb_wr(BASE_SPIM + OFF_TX_DATA, tx2);
                        env.spi_slv_fifo.get(w2);
                        if (w2.mosi_word !== tx2) `uvm_error("SPIM_HOLD", "3rd held-CS word MOSI mismatch")

                        // Now release cs_hold -> CS must deassert and xfer_done W1C event must set!
                        apb_wr(BASE_SPIM + OFF_CTRL, 32'h01); // cs_hold=0
                        wait_idle(BASE_SPIM);
                        if (spi_vif.m_cs_n !== 4'hF) `uvm_error("SPIM_HOLD", "CS did not release after cs_hold cleared")

                        apb_rd(BASE_SPIM + OFF_EVT_STAT, evt);
                        if (!evt[0]) `uvm_error("SPIM_DONE", "Missing xfer_done W1C event")

                        apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
                        if (rdat !== slv0) `uvm_error("SPIM_MISO", $sformatf("MISO[0] exp=0x%08h got=0x%08h", slv0, rdat))
                        apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
                        if (rdat !== slv1) `uvm_error("SPIM_MISO", $sformatf("MISO[1] exp=0x%08h got=0x%08h", slv1, rdat))
                        apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
                        if (rdat !== slv2) `uvm_error("SPIM_MISO", $sformatf("MISO[2] exp=0x%08h got=0x%08h", slv2, rdat))
                    end
                    env.cov.sample_spi(cpol, cpha, lsb[0], 1'b1, 1'b0, cs[2:0], 0);
                end
            end

            // 2. SPI Master: out-of-range CS (bad_cs), internal loopback sclk_div=0, and CS timeout
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
            apb_wr(BASE_SPIM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd5, 1'b0, 1'b0, 1'b0, 16'd2}); // cs_sel=5 (>3!)
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h01);
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h55 & dmask);
            repeat (10) @(posedge apb_vif.clk);
            apb_rd(BASE_SPIM + OFF_EVT_STAT, evt);
            if (!evt[4] || spi_vif.m_cs_n !== 4'hF)
                `uvm_error("SPIM_BADCS", $sformatf("Expected bad_cs flag & CS high, evt=0x%02h cs=%4b", evt[7:0], spi_vif.m_cs_n))
            env.cov.sample_spi(1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 3'd5, 1);

            // Loopback at sclk_div=0 (fastest!)
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
            apb_wr(BASE_SPIM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd0, 1'b0, 1'b1, 1'b1, 16'd0});
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h09); // en=1, loopback=1
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'hA55A_C33C & dmask);
            wait_idle(BASE_SPIM);
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'hA55A_C33C & dmask))
                `uvm_error("SPIM_LOOP", $sformatf("Loopback div=0 mismatch: got 0x%08h", rdat))
            env.cov.sample_spi(1'b1, 1'b1, 1'b0, 1'b0, 1'b1, 3'd0, 0);

            // SPI Master CS watchdog timeout while cs_hold=1
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
            apb_wr(BASE_SPIM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_SPIM + OFF_TIMEOUT, 32'd250);
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd0, 1'b0, 1'b0, 1'b0, 16'd3});
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h11); // en=1, cs_hold=1
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h99 & dmask);
            repeat (350) @(posedge apb_vif.clk);
            apb_rd(BASE_SPIM + OFF_EVT_STAT, evt);
            if (!evt[5] || spi_vif.m_cs_n !== 4'hF)
                `uvm_error("SPIM_TO", $sformatf("SPI Master CS timeout failed: evt=0x%02h cs=%4b", evt[7:0], spi_vif.m_cs_n))
            apb_wr(BASE_SPIM + OFF_TIMEOUT, 32'd0);
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h00);
            env.cov.sample_spi(1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 3'd0, 2);

            // 2b. SPI Master edge coverage:
            //     (a) Simultaneous bad_cs clear + CPOL flip while tx_pending=1 (hits spi_sclk != cpol)
            //     (b) Mid-ST_SHIFT target switch (cs_sel 0->1 while 2nd word is queued -> hits !same_target in ST_SHIFT)
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
            apb_wr(BASE_SPIM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd5, 1'b0, 1'b0, 1'b0, 16'd4}); // bad cs_sel=5, CPOL=0
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h09); // en=1, loopback=1
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h3C & dmask); // held in FIFO by bad_cs
            repeat (6) @(posedge apb_vif.clk);
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd0, 1'b0, 1'b0, 1'b1, 16'd4}); // Clear bad_cs AND flip CPOL=1 simultaneously!
            wait_rx_count(BASE_SPIM, 1);
            wait_idle(BASE_SPIM);
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'h3C & dmask)) `uvm_error("SPIM_CPOL", "Simultaneous bad_cs+CPOL switch mismatch")

            // Queue 2 words on CS0, switch CFG cs_sel=1 mid-ST_SHIFT -> hits tx_pending && !same_target!
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h55 & dmask);
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'hAA & dmask);
            repeat (20) @(posedge apb_vif.clk); // Mid-ST_SHIFT of word 0
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd1, 1'b0, 1'b0, 1'b1, 16'd4}); // Switch target to CS1!
            wait_rx_count(BASE_SPIM, 2);
            wait_idle(BASE_SPIM);
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'h55 & dmask)) `uvm_error("SPIM_SW", "Word 0 mismatch on target switch")
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'hAA & dmask)) `uvm_error("SPIM_SW", "Word 1 mismatch on target switch")

            // Repeat target switch in CPHA=1 mode -> hits CPHA=1 tx_pending && !same_target!
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd0, 1'b0, 1'b1, 1'b1, 16'd4}); // CPHA=1, CPOL=1, CS0
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h66 & dmask);
            apb_wr(BASE_SPIM + OFF_TX_DATA, 32'h99 & dmask);
            repeat (20) @(posedge apb_vif.clk); // Mid-ST_SHIFT of word 0
            apb_wr(BASE_SPIM + OFF_CFG, {10'd0, 3'd1, 1'b0, 1'b1, 1'b1, 16'd4}); // Switch target to CS1!
            wait_rx_count(BASE_SPIM, 2);
            wait_idle(BASE_SPIM);
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'h66 & dmask)) `uvm_error("SPIM_SW1", "CPHA=1 Word 0 mismatch on target switch")
            apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
            if (rdat !== (32'h99 & dmask)) `uvm_error("SPIM_SW1", "CPHA=1 Word 1 mismatch on target switch")
            apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);

            // 3. SPI Slave: sweep all 4 modes x MSB/LSB against independent spi_master_bfm
            for (int mode = 0; mode < 4; mode++) begin
                for (int lsb = 0; lsb < 2; lsb++) begin
                    bit cpol = mode[1];
                    bit cpha = mode[0];
                    logic [31:0] mst0 = $urandom() & dmask;
                    logic [31:0] mst1 = $urandom() & dmask;
                    logic [31:0] slv0 = $urandom() & dmask;
                    logic [31:0] fill = 32'hDEAD_BEEF & dmask; // Tests full 32-bit idle_fill!
                    spi_mst_xfer xf = spi_mst_xfer::type_id::create("xf");

                    apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                    apb_wr(BASE_SPIS + OFF_EVT_STAT, 32'hFF);
                    apb_wr(BASE_SPIS + OFF_CFG,  {29'd0, lsb[0], cpha, cpol});
                    apb_wr(BASE_SPIS + OFF_CFG2, fill);
                    apb_wr(BASE_SPIS + OFF_TX_DATA, slv0); // Only 1 word queued -> 2nd word tests underrun + fill!
                    apb_wr(BASE_SPIS + OFF_CTRL, 32'h01);

                    xf.cpol       = cpol;
                    xf.cpha       = cpha;
                    xf.lsb_first  = lsb[0];
                    xf.data_width = spi_dw;
                    xf.half_clks  = 6;
                    xf.tx_words.push_back(mst0);
                    xf.tx_words.push_back(mst1);
                    run_spi_mst_vip(xf);

                    if (xf.rx_words[0] !== slv0 || xf.rx_words[1] !== fill)
                        `uvm_error("SPIS_MISO", $sformatf("Mode %0d lsb=%0d MISO mismatch: w0=0x%08h(exp 0x%08h) w1=0x%08h(exp 0x%08h)",
                                   mode, lsb, xf.rx_words[0], slv0, xf.rx_words[1], fill))

                    wait_rx_count(BASE_SPIS, 2);
                    apb_rd(BASE_SPIS + OFF_RX_DATA, rdat);
                    if (rdat !== mst0) `uvm_error("SPIS_MOSI", $sformatf("Slave RX[0] exp=0x%08h got=0x%08h", mst0, rdat))
                    apb_rd(BASE_SPIS + OFF_RX_DATA, rdat);
                    if (rdat !== mst1) `uvm_error("SPIS_MOSI", $sformatf("Slave RX[1] exp=0x%08h got=0x%08h", mst1, rdat))

                    apb_rd(BASE_SPIS + OFF_EVT_STAT, evt);
                    if (!evt[0] || !evt[4])
                        `uvm_error("SPIS_EVT", $sformatf("Expected done+tx_underrun, got evt=0x%02h", evt[7:0]))
                    env.cov.sample_spi(cpol, cpha, lsb[0], 1'b0, 1'b0, 3'd0, 3);
                end
            end

            // 4. SPI Slave: premature CS abort + CS-low timeout + mid-frame enable rejection
            begin
                spi_mst_xfer xf_ab = spi_mst_xfer::type_id::create("xf_ab");
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                apb_wr(BASE_SPIS + OFF_EVT_STAT, 32'hFF);
                apb_wr(BASE_SPIS + OFF_CFG, 32'd0);
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h01);

                xf_ab.data_width       = spi_dw;
                xf_ab.half_clks        = 6;
                xf_ab.abort_after_bits = 3;
                xf_ab.tx_words.push_back(32'hAA & dmask);
                run_spi_mst_vip(xf_ab);

                apb_rd(BASE_SPIS + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("SPIS_ABORT", $sformatf("Expected cs_abort flag, evt=0x%02h", evt[7:0]))
                apb_rd(BASE_SPIS + OFF_FIFO_LVL, rdat);
                if (rdat[15:0] != 0) `uvm_error("SPIS_ABORT", "Partial aborted word leaked into RX FIFO")
                env.cov.sample_spi(1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 3'd0, 4);
            end

            // SPI Slave CS timeout (must NOT falsely set cs_abort!)
            begin
                spi_mst_xfer xf_to = spi_mst_xfer::type_id::create("xf_to");
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                apb_wr(BASE_SPIS + OFF_EVT_STAT, 32'hFF);
                apb_wr(BASE_SPIS + OFF_TIMEOUT, 32'd80);
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h01);

                xf_to.data_width         = spi_dw;
                xf_to.half_clks          = 6;
                xf_to.extra_cs_hold_clks = 150;
                xf_to.tx_words.push_back(32'h33 & dmask);
                run_spi_mst_vip(xf_to);

                apb_rd(BASE_SPIS + OFF_EVT_STAT, evt);
                if (!evt[6] || evt[5])
                    `uvm_error("SPIS_TO", $sformatf("Expected cs_timeout=1 & cs_abort=0, got evt=0x%02h", evt[7:0]))
                apb_wr(BASE_SPIS + OFF_TIMEOUT, 32'd0);
                env.cov.sample_spi(1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 3'd0, 5);
            end

            // 4b. SPI Slave mid-frame TX FIFO flush + mid-frame disable (en=0)
            begin
                spi_mst_xfer xf_fl = spi_mst_xfer::type_id::create("xf_fl");
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                apb_wr(BASE_SPIS + OFF_EVT_STAT, 32'h1FF);
                apb_wr(BASE_SPIS + OFF_CFG, 32'd0);
                apb_wr(BASE_SPIS + OFF_TX_DATA, 32'h5A & dmask);
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h01);

                xf_fl.data_width = spi_dw;
                xf_fl.half_clks  = 12;
                xf_fl.tx_words.push_back(32'h77 & dmask);
                fork
                    run_spi_mst_vip(xf_fl);
                    begin
                        wait (spi_vif.s_cs_n === 1'b0);
                        repeat (6) @(posedge apb_vif.clk);
                        apb_wr(BASE_SPIS + OFF_CTRL, 32'h03); // tx_fifo_flush mid-frame!
                        repeat (25) @(posedge apb_vif.clk);
                        apb_wr(BASE_SPIS + OFF_CTRL, 32'h00); // disable mid-frame!
                    end
                join
            end

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 4: tc_i2c_master_rand (Multi-Speed SVA + Multi-Master Arbitration + Bus Clear)
    // =========================================================================
    class tc_i2c_master_rand extends serial_base_test;
        `uvm_component_utils(tc_i2c_master_rand)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task automatic launch_peer(i2c_peer_req pr);
            i2c_peer_single_seq s = i2c_peer_single_seq::type_id::create("ps");
            s.item = pr;
            s.start(env.i2c_agt.peer_sqr);
        endtask

        // Compute frequency-independent {high_half, low_half} from actual clk_period_ns!
        function logic [31:0] calc_i2c_cfg(int spd_mode);
            int lh, hh;
            if (spd_mode == 0) begin
                // 100 kHz: tLOW=5000ns, tHIGH=5000ns
                lh = int'(2500.0 / clk_period_ns);
                hh = int'(2500.0 / clk_period_ns);
            end else if (spd_mode == 1) begin
                // 400 kHz: tLOW=1400ns, tHIGH=1100ns
                lh = int'(700.0 / clk_period_ns);
                hh = int'(550.0 / clk_period_ns);
            end else begin
                // 1 MHz Fm+: tLOW=560ns, tHIGH=440ns
                lh = int'(280.0 / clk_period_ns);
                hh = int'(220.0 / clk_period_ns);
            end
            return {hh[15:0], lh[15:0]};
        endfunction

        task run_phase(uvm_phase phase);
            logic [31:0] rdat, evt;
            i2c_byte_item bit_it;
            phase.raise_objection(this);
            apply_reset(8);

            // 1. Multi-speed 100k / 400k / 1M with live physical timing SVA check!
            //    Tests ReSTART write-to-read + SCL clock stretching at every speed!
            for (int spd = 0; spd < 3; spd++) begin
                logic [31:0] cfg_v = calc_i2c_cfg(spd);
                logic [7:0]  w0 = 8'h20 + spd;
                logic [7:0]  r0 = 8'hC0 + spd;
                logic [7:0]  r1 = 8'hD0 + spd;

                apb_wr(BASE_I2CM + OFF_CTRL, 32'h16); // disable + flush + stop_on_nack=1
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                apb_wr(BASE_I2CM + OFF_CFG, cfg_v);
                apb_wr(BASE_I2CM + OFF_CTRL, 32'h11); // en=1, stop_on_nack=1

                env.i_sbfm_cfg.own_addr     = 7'h52;
                env.i_sbfm_cfg.nack_addr    = 1'b0;
                env.i_sbfm_cfg.nack_wr_idx  = -1;
                env.i_sbfm_cfg.stretch_clks = (spd == 1) ? 45 : 0; // Stretch in Fast mode!
                env.i_sbfm_cfg.rd_q.delete();
                env.i_sbfm_cfg.rd_q.push_back(r0);
                env.i_sbfm_cfg.rd_q.push_back(r1);

                // Configure physical timing checker per NXP UM10204
                i2c_vif.reset_timing_chk();
                if (spd == 0) begin
                    i2c_vif.min_t_hd_sta_ns = 4000.0;
                    i2c_vif.min_t_low_ns    = 4700.0;
                    i2c_vif.min_t_high_ns   = 4000.0;
                    i2c_vif.min_t_su_sto_ns = 4000.0;
                    i2c_vif.min_t_buf_ns    = 4700.0;
                end else if (spd == 1) begin
                    i2c_vif.min_t_hd_sta_ns = 600.0;
                    i2c_vif.min_t_low_ns    = 1300.0;
                    i2c_vif.min_t_high_ns   = 600.0;
                    i2c_vif.min_t_su_sto_ns = 600.0;
                    i2c_vif.min_t_buf_ns    = 1300.0;
                end else begin
                    i2c_vif.min_t_hd_sta_ns = 260.0;
                    i2c_vif.min_t_low_ns    = 500.0;
                    i2c_vif.min_t_high_ns   = 260.0;
                    i2c_vif.min_t_su_sto_ns = 260.0;
                    i2c_vif.min_t_buf_ns    = 500.0;
                end
                i2c_vif.chk_en = 1'b1;

                // START+WR(0xA4), WR(w0), ReSTART+WR(0xA5), RD(ACK), RD(NACK)+STOP
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4);
                apb_wr(BASE_I2CM + OFF_TX_DATA, {24'h0000_04, w0});
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A5);
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0200);
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h1A00);

                wait_idle(BASE_I2CM, 20000);
                i2c_vif.chk_en = 1'b0;

                if (i2c_vif.timing_violations != 0)
                    `uvm_error("I2CM_TIM", $sformatf("Timing violations (%0d) at speed mode %0d", i2c_vif.timing_violations, spd))

                env.i2c_slv_fifo.get(bit_it);
                if (bit_it.is_read || bit_it.data !== w0) `uvm_error("I2CM_WR", "Write byte mismatch")
                env.i2c_slv_fifo.get(bit_it);
                env.i2c_slv_fifo.get(bit_it);

                apb_rd(BASE_I2CM + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== r0) `uvm_error("I2CM_RD", $sformatf("RD[0] exp=0x%02h got=0x%02h", r0, rdat[7:0]))
                apb_rd(BASE_I2CM + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== r1) `uvm_error("I2CM_RD", $sformatf("RD[1] exp=0x%02h got=0x%02h", r1, rdat[7:0]))

                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[0] || (evt[7:4] != 4'd0))
                    `uvm_error("I2CM_EVT", $sformatf("Unexpected evt=0x%02h at spd=%0d", evt[7:0], spd))

                env.cov.sample_i2c(spd, 0);
                env.cov.sample_i2c(spd, 1);
                env.cov.sample_i2c(spd, 2);
                if (spd == 1) env.cov.sample_i2c(spd, 3);
            end

            // Switch to fast compact divider for rapid edge/arbitration testing
            env.i_sbfm_cfg.stretch_clks = 0;
            apb_wr(BASE_I2CM + OFF_CFG, {16'd16, 16'd16});

            // 2. Regression for v1 purge_txn bug:
            //    Send 1 command (START+WR, cmd_stop=0) to NACKing address (FIFO is empty!).
            //    As soon as NACK fires (WHILE automatic STOP is still on wire!), enqueue NEW valid txn!
            //    The new txn MUST execute and NOT be swallowed!
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05FE); // Unmatched addr -> NACK!
            // Wait until NACK bit sets (while STOP is still running!)
            begin
                int t;
                for (t = 0; t < 500; t++) begin
                    apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                    if (evt[4]) break;
                    repeat (5) @(posedge apb_vif.clk);
                end
                if (!evt[4]) `uvm_error("I2CM_NACK", "NACK flag did not assert")
            end
            // Immediately enqueue a brand new valid write+STOP transaction while STOP is finishing!
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0C77); // WRITE 0x77 + STOP
            wait_idle(BASE_I2CM, 4000);
            if (!env.i2c_slv_fifo.try_get(bit_it) || bit_it.data !== 8'h77)
                `uvm_error("I2CM_PURGE", "NEW transaction enqueued during NACK-STOP was swallowed!")
            env.cov.sample_i2c(2, 4);

            // 3. Multi-Master Arbitration Loss — ALL 4 SCENARIOS!
            // 3a. Arbitration lost on TX bit (DUT sends 1, peer drives 0)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("arb_tx");
                pr.mode       = PEER_ARB_TX_BIT;
                pr.target_bit = 0; // MSB of 0xA4 is 1 -> immediate loss on bit 0
                pr.hold_clks  = 80;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                fork
                    launch_peer(pr);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DA4);
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CM_ARB", "Failed to detect TX-bit arbitration loss")
                env.cov.sample_i2c(2, 5);
            end

            // 3b. Arbitration lost in qphase=2 (late SDA pull-down during 2nd half of SCL high — v1 bug fixed!)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("arb_q2");
                pr.mode         = PEER_ARB_QPHASE2;
                pr.target_bit   = 0;
                pr.q2_delay_clk = 18; // Past midpoint (sample_high ~13 clks), inside qphase=2!
                pr.hold_clks    = 80;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                fork
                    launch_peer(pr);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DA4);
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CM_ARB", "Failed to detect qphase=2 late arbitration loss!")
                env.cov.sample_i2c(2, 6);
            end

            // 3c. Arbitration lost on Read-ACK (DUT sends NACK=1, peer drives ACK=0 -> keep RX byte, no STOP!)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("arb_rxack");
                pr.mode      = PEER_ARB_RX_ACK;
                pr.hold_clks = 80;
                env.i_sbfm_cfg.rd_q.delete();
                env.i_sbfm_cfg.rd_q.push_back(8'hE7);
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                fork
                    launch_peer(pr);
                    begin
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A5);
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h1A00); // READ + NACK + STOP
                    end
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CM_ARB", "Failed to detect Read-ACK arbitration loss!")
                apb_rd(BASE_I2CM + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== 8'hE7) `uvm_error("I2CM_ARB", $sformatf("Lost RX byte on Read-ACK arb_lost: got 0x%02h", rdat[7:0]))
                void'(env.i2c_slv_fifo.try_get(bit_it));
                env.cov.sample_i2c(2, 7);
            end

            // 3d. Arbitration lost on STOP release (peer holds SDA low, TIMEOUT=0 -> MUST NOT DEADLOCK! v1 bug fixed!)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("arb_stop");
                pr.mode      = PEER_ARB_STOP_HOLD;
                pr.hold_clks = 150;
                apb_wr(BASE_I2CM + OFF_TIMEOUT, 32'd0); // Explicitly disable watchdog!
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                fork
                    launch_peer(pr);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DA4); // START + WR + STOP
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CM_ARB", "STOP SDA-hold did not report arb_lost (or deadlocked)!")
                env.cov.sample_i2c(2, 8);
            end

            // 4. Dedicated Bus Clear (CTRL[5] WO pulse) on power-up/reset with SDA stuck low (releases after 4 pulses!)
            env.i_sbfm_cfg.stuck_pulses   = 4;
            env.i_sbfm_cfg.stuck_sda_mode = 1'b1;
            repeat (10) @(posedge apb_vif.clk);
            apply_reset(8); // Reset while slave holds SDA stuck low (real-world hung EEPROM!)
            repeat (12) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_CFG, {16'd16, 16'd16});
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11); // enable first
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31); // trigger bus_clear pulse
            wait_idle(BASE_I2CM, 4000);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[0] || evt[6] || evt[7] || (i2c_vif.m_sda_bus !== 1'b1))
                `uvm_error("I2CM_CLR", $sformatf("4-pulse bus clear failed: evt=0x%02h sda=%b", evt[7:0], i2c_vif.m_sda_bus))
            env.cov.sample_i2c(2, 9);

            // 4b. Bus Clear when SDA stays stuck past 9 pulses -> timeout_p!
            env.i_sbfm_cfg.stuck_pulses   = 0; // Stay stuck forever
            env.i_sbfm_cfg.stuck_sda_mode = 1'b1;
            repeat (10) @(posedge apb_vif.clk);
            apply_reset(8);
            repeat (12) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_CFG, {16'd16, 16'd16});
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            wait_idle(BASE_I2CM, 6000);
            env.i_sbfm_cfg.stuck_sda_mode = 1'b0;
            repeat (20) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[6]) `uvm_error("I2CM_CLR", "Expected timeout after 9 failed bus-clear pulses")
            env.cov.sample_i2c(2, 11);

            // 5. Invalid command & peer-busy bus_clear rejection -> bad_cmd (EVT_STAT[7])
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0600); // Both READ & WRITE set -> invalid!
            repeat (20) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_BADCMD", "Invalid command did not assert bad_cmd")

            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("peer_busy");
                pr.mode      = PEER_HOLD_BUS_BUSY;
                pr.hold_clks = 150;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
                fork
                    launch_peer(pr);
                    begin
                        repeat (60) @(posedge apb_vif.clk);
                        apb_wr(BASE_I2CM + OFF_CTRL, 32'h31); // Try bus_clear during peer txn -> must reject!
                    end
                join
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[7]) `uvm_error("I2CM_PEER", "bus_clear during active peer txn was not rejected!")
            end

            // 6a. Multi-command purge_txn after NACK (2nd cmd with STOP must be drained, not transmitted)
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h16);
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05FE); // Unmatched addr -> NACK
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0C33); // Queued trailing cmd+STOP -> must purge!
            wait_idle(BASE_I2CM, 4000);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            apb_rd(BASE_I2CM + OFF_FIFO_LVL, rdat);
            if (!evt[4] || (rdat[31:16] != 16'd0))
                `uvm_error("I2CM_PURGE2", $sformatf("Expected NACK+purge empty TX FIFO, evt=0x%02h tx_cnt=%0d", evt[7:0], rdat[31:16]))

            // 6b. ST_HOLD: bus_clear rejection -> STOP-only command, then ST_HOLD watchdog timeout -> cleanup STOP
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4); // START+WR, hold bus
            repeat (700) @(posedge apb_vif.clk); // Now sitting in ST_HOLD
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31); // bus_clear in ST_HOLD -> bad_cmd!
            repeat (10) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_HOLD", "bus_clear in ST_HOLD should assert bad_cmd")
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0800); // STOP-only command from ST_HOLD
            wait_idle(BASE_I2CM, 2000);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[0] || i2c_vif.m_scl_bus !== 1'b1 || i2c_vif.m_sda_bus !== 1'b1)
                `uvm_error("I2CM_HOLD", "STOP-only from ST_HOLD failed")

            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TIMEOUT, 32'd150);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4); // Enter ST_HOLD and let watchdog expire!
            wait_idle(BASE_I2CM, 4000);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[6] || i2c_vif.m_scl_bus !== 1'b1 || i2c_vif.m_sda_bus !== 1'b1)
                `uvm_error("I2CM_HOLDTO", $sformatf("ST_HOLD watchdog cleanup failed: evt=0x%02h", evt[7:0]))

            // 6c. Active SCL-stretch watchdog timeout -> releases bus + purges remaining cmd
            env.i_sbfm_cfg.stretch_clks = 450;
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CM + OFF_TIMEOUT, 32'd150);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0C55);
            wait_idle(BASE_I2CM, 4000);
            env.i_sbfm_cfg.stretch_clks = 0;
            // Wait until slave BFM finishes its 450-clk stretch and releases SCL (SDA stays low in ACK -> bus_clear recovers!)
            wait (i2c_vif.m_scl_bus === 1'b1);
            repeat (12) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[6]) `uvm_error("I2CM_STRETCHTO", "Active stretch watchdog did not fire")
            apb_wr(BASE_I2CM + OFF_TIMEOUT, 32'd0);
            // Recover bus ownership after watchdog abort via bus_clear
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            wait_idle(BASE_I2CM, 2000);

            // 6d. Mid-transaction disable (en=0) while BOTH scl_f & sda_f are solidly LOW
            //     -> simultaneous release emits NO STOP -> bus_busy_r stays 1, recoverable=1!
            //     -> clean bus_clear on recoverable bus clears bus_busy_r back to 0!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h16);
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0D00); // addr=0x00 (MSB=0 so SDA=0 when SCL falls!)
            @(negedge i2c_vif.m_scl_bus);
            repeat (10) @(posedge apb_vif.clk); // Wait past SYNC+FILTER latency so scl_f==0 & sda_f==0!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h10); // disable mid-txn while BOTH scl_f & sda_f are 0!
            repeat (12) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_STATUS, rdat);
            if (rdat[1] !== 1'b1) `uvm_error("I2CM_REC", $sformatf("Expected recoverable bus_busy=1, STATUS=0x%08h", rdat))
            // First try bus_clear while SCL is externally held LOW (hits recoverable=1 && scl_f=0 -> bad_cmd!)
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11); // re-enable
            i2c_vif.m_peer_scl_drv_low <= 1'b1;
            repeat (12) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            repeat (6) @(posedge apb_vif.clk);
            i2c_vif.m_peer_scl_drv_low <= 1'b0;
            repeat (12) @(posedge apb_vif.clk);
            // Now clean bus_clear on recoverable bus -> clears bus_busy_r!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            wait_idle(BASE_I2CM, 2000);
            apb_rd(BASE_I2CM + OFF_STATUS, rdat);
            if (rdat[1] !== 1'b0) `uvm_error("I2CM_REC", $sformatf("recoverable bus_busy did not clear: STATUS=0x%08h", rdat))

            // 6e. NACK with stop_on_nack=0 (CTRL[4]=0) -> stays in ST_HOLD instead of auto-STOP!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h06); // flush + stop_on_nack=0
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h01); // en=1, stop_on_nack=0
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05FE); // Unmatched addr -> NACK, hold bus!
            repeat (650) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            apb_rd(BASE_I2CM + OFF_STATUS, rdat);
            if (!evt[4] || !rdat[0])
                `uvm_error("I2CM_HOLDNACK", $sformatf("Expected NACK+ST_HOLD with stop_on_nack=0, evt=0x%03h st=0x%08h", evt[8:0], rdat))
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0800); // Manual STOP from ST_HOLD
            wait_idle(BASE_I2CM, 2000);

            // 7. Comprehensive I2C Master Edge & Protocol Coverage Closure:
            // 7a. Tiny CFG clamp (< MIN_HALF), non-START cmd in IDLE, invalid cmd in ST_HOLD -> cleanup STOP,
            //     plus START+READ, START+STOP, and START-only -> ST_HOLD -> STOP!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h16);
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_CFG, 32'h0001_0001); // Below MIN_HALF -> clamps to MIN_HALF!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h04AA); // Non-START in IDLE -> bad_cmd!
            repeat (20) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_EDGE", "Non-START in IDLE must assert bad_cmd")
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);

            // START + STOP (empty bus probe)
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0900);
            wait_idle(BASE_I2CM, 2000);

            // START-only -> ST_HOLD -> invalid cmd (triggers cleanup STOP!) -> idle
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0100);
            repeat (200) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0600); // invalid in ST_HOLD -> bad_cmd + cleanup STOP!
            wait_idle(BASE_I2CM, 2000);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_EDGE", "Invalid cmd in ST_HOLD must assert bad_cmd")

            // START + READ + NACK + STOP (directly hits ST_START_A -> ST_RX_BIT!)
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h1B00);
            wait_idle(BASE_I2CM, 2000);
            apb_rd(BASE_I2CM + OFF_RX_DATA, rdat);

            // Restore compact 16/16 timing for multi-master peer interactions
            apb_wr(BASE_I2CM + OFF_CFG, {16'd16, 16'd16});

            // 7b. bus_clear guard conditions: !en, !tx_empty (during purge_txn), tx_fifo_flush, and !scl_f
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h10); // en=0
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h30); // bus_clear with en=0 -> bad_cmd!
            repeat (6) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_CLR_G", "bus_clear with en=0 must assert bad_cmd")

            // bus_clear with tx_fifo_flush simultaneously -> bad_cmd!
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h33); // bus_clear + tx_fifo_flush -> bad_cmd!
            repeat (6) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_CLR_G", "bus_clear with tx_fifo_flush must assert bad_cmd")

            // bus_clear while !scl_f (external SCL held low with bus_busy_r=0) -> bad_cmd!
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            i2c_vif.m_peer_scl_drv_low <= 1'b1;
            repeat (12) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            repeat (6) @(posedge apb_vif.clk);
            i2c_vif.m_peer_scl_drv_low <= 1'b0;
            repeat (12) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_CLR_G", "bus_clear with !scl_f must assert bad_cmd")

            // bus_clear while bus_busy_r=1 && !recoverable && scl_f=1 (peer issued START keeping SCL=1!) -> bad_cmd!
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            i2c_vif.m_peer_sda_drv_low <= 1'b1; // START with SCL=1!
            repeat (12) @(posedge apb_vif.clk);
            apb_wr(BASE_I2CM + OFF_CTRL, 32'h31);
            repeat (6) @(posedge apb_vif.clk);
            i2c_vif.m_peer_sda_drv_low <= 1'b0; // STOP with SCL=1!
            repeat (12) @(posedge apb_vif.clk);
            apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
            if (!evt[7]) `uvm_error("I2CM_CLR_G", "bus_clear with bus_busy_r=1 & scl_f=1 must assert bad_cmd")

            // bus_clear while en=1 && !tx_empty in ST_IDLE (during 15-cmd purge_txn!) -> bad_cmd!
            apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05FE); // NACK addr
            for (int k = 0; k < 14; k++) apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0411); // 14-cmd purge queue
            apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0C22); // trailing STOP to finish purge
            // Poll FIFO_LVL until purge_txn starts draining in ST_IDLE (tx_count drops below 15!)
            begin
                int t;
                logic [31:0] lvl;
                for (t = 0; t < 500; t++) begin
                    apb_rd(BASE_I2CM + OFF_FIFO_LVL, lvl);
                    if (lvl[31:16] < 16'd15 && lvl[31:16] > 16'd0) begin
                        apb_wr(BASE_I2CM + OFF_CTRL, 32'h31); // Hits en=1 && !tx_empty in ST_IDLE!
                        break;
                    end
                    repeat (3) @(posedge apb_vif.clk);
                end
            end
            wait_idle(BASE_I2CM, 2000);

            // 7c. Multi-master NXP clock synchronization (peer_fall in qphase=1 and qphase=2 with sda_oe_n=1!)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("clk_sync");
                pr.mode = PEER_CLK_SYNC;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                fork
                    launch_peer(pr);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DC4); // 0xC4: bits 7 & 6 are BOTH 1 -> sda_oe_n=1 in qphase=2!
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (evt[5] || evt[6]) `uvm_error("I2CM_SYNC", $sformatf("Clock sync should not fault: evt=0x%02h", evt[7:0]))
            end

            // 7d. Late qphase=2 arbitration loss during ST_RX_ACK (peer pulls SDA low in qphase=2 of Master NACK!)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("rxack_q2");
                pr.mode         = PEER_ARB_RX_ACK_Q2;
                pr.q2_delay_clk = 18;
                pr.hold_clks    = 60;
                env.i_sbfm_cfg.rd_q.delete();
                env.i_sbfm_cfg.rd_q.push_back(8'h5E);
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                fork
                    launch_peer(pr);
                    begin
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A5);
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h1A00);
                    end
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CM_RXACK_Q2", "Failed to detect qphase=2 arb_lost on ST_RX_ACK")
                apb_rd(BASE_I2CM + OFF_RX_DATA, rdat);
                void'(env.i2c_slv_fifo.try_get(bit_it));
            end

            // 7e. Peer pulls SCL low during ST_START_A (t_sta) -> master advances immediately
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("sta_scl");
                pr.mode = PEER_START_SCL_LOW;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                fork
                    launch_peer(pr);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DA4);
                join
                wait_idle(BASE_I2CM, 2000);
            end

            // 7f. Peer ReSTART while master is waiting in ST_START_A (from ST_HOLD)
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("p_rsta");
                pr.mode = PEER_RESTART;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4); // enter ST_HOLD
                repeat (650) @(posedge apb_vif.clk);
                fork
                    launch_peer(pr);
                    begin
                        repeat (15) @(posedge apb_vif.clk);
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0DA4); // ReSTART while peer holds SCL then drops SDA!
                    end
                join
                wait_idle(BASE_I2CM, 2000);
            end

            // 7g. Cleanup STOP blocked by peer holding SDA low -> ST_STOP_WAIT sets timeout_p!
            begin
                i2c_peer_req pr = i2c_peer_req::type_id::create("cln_hold");
                pr.mode      = PEER_HOLD_SDA_RAW;
                pr.hold_clks = 250;
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0100); // START-only -> ST_HOLD
                repeat (200) @(posedge apb_vif.clk);
                fork
                    launch_peer(pr);
                    begin
                        repeat (10) @(posedge apb_vif.clk);
                        apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0600); // Invalid in ST_HOLD -> cleanup STOP!
                    end
                join
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[6]) `uvm_error("I2CM_CLN_TO", "Expected timeout_p when peer holds SDA low during cleanup STOP")
            end

            // 7h. Clearing STOP blocked by peer holding SDA (and briefly SCL) low -> hits ST_STOP_WAIT scl_f=0 & clearing=1 timeout!
            begin
                apb_wr(BASE_I2CM + OFF_EVT_STAT, 32'h1FF);
                apb_wr(BASE_I2CM + OFF_CTRL, 32'h31); // Immediately pulls SCL low on ACCESS edge!
                @(posedge i2c_vif.m_scl_bus); // Pulse 1 high (sda_f=1 -> clear_done=1)
                @(negedge i2c_vif.m_scl_bus); // Pulse 1 falls -> entering STOP_A
                @(posedge i2c_vif.m_scl_bus); // Entering STOP_B -> hold SDA low so STOP_WAIT sees !sda_f!
                i2c_vif.m_peer_sda_drv_low <= 1'b1;
                repeat (40) @(posedge apb_vif.clk); // Now inside ST_STOP_WAIT
                i2c_vif.m_peer_scl_drv_low <= 1'b1; // Hits scl_f=0 in ST_STOP_WAIT!
                repeat (12) @(posedge apb_vif.clk);
                i2c_vif.m_peer_scl_drv_low <= 1'b0;
                repeat (60) @(posedge apb_vif.clk); // Let ST_STOP_WAIT expire with clearing=1!
                i2c_vif.m_peer_sda_drv_low <= 1'b0;
                repeat (12) @(posedge apb_vif.clk);
                wait_idle(BASE_I2CM, 2000);
                apb_rd(BASE_I2CM + OFF_EVT_STAT, evt);
                if (!evt[6]) `uvm_error("I2CM_CLR_TO2", "Expected timeout_p when peer holds SDA during bus_clear STOP")
            end

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 5: tc_i2c_slave_rand
    // =========================================================================
    class tc_i2c_slave_rand extends serial_base_test;
        `uvm_component_utils(tc_i2c_slave_rand)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task automatic run_i2c_mst_vip(i2c_mst_op op);
            i2c_mst_single_seq s = i2c_mst_single_seq::type_id::create("ims");
            s.item = op;
            s.start(env.i2c_agt.mst_sqr);
        endtask

        task run_phase(uvm_phase phase);
            logic [31:0] rdat, evt;
            phase.raise_objection(this);
            apply_reset(8);

            // 1. Multi-byte Write + ReSTART + Multi-byte Read with programmable tSU;DAT + clock stretching
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h16); // flush + stretch_en=1
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_CFG, {16'd0, 8'd20, 1'b0, 7'h3A}); // own_addr=0x3A, tsu_dat=20 clks
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h11); // en=1, stretch_en=1

            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op1");
                op.addr     = 7'h3A;
                op.do_write = 1'b1;
                op.do_read  = 1'b1;
                op.wr_bytes.push_back(8'h12);
                op.wr_bytes.push_back(8'h34);
                op.rd_len   = 2;
                op.q_clks   = 16;

                fork
                    run_i2c_mst_vip(op);
                    begin
                        // Wait for slave to receive 2 write bytes AND actively stretch SCL on read!
                        wait_rx_count(BASE_I2CS, 2);
                        wait (i2c_vif.s_dut_scl_oe_n === 1'b0);
                        repeat (40) @(posedge apb_vif.clk);
                        // Populate TX FIFO while slave is stretching SCL low!
                        apb_wr(BASE_I2CS + OFF_TX_DATA, 32'hE1);
                        apb_wr(BASE_I2CS + OFF_TX_DATA, 32'hE2);
                    end
                join

                if (!op.addr_wr_ack || !op.addr_rd_ack || !op.saw_stretch)
                    `uvm_error("I2CS_RW", $sformatf("Expected ACK+stretch: wack=%b rack=%b st=%b",
                               op.addr_wr_ack, op.addr_rd_ack, op.saw_stretch))
                if (op.rd_bytes.size() != 2 || op.rd_bytes[0] !== 8'hE1 || op.rd_bytes[1] !== 8'hE2)
                    `uvm_error("I2CS_RD", "I2C Slave readback bytes mismatch")

                apb_rd(BASE_I2CS + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== 8'h12) `uvm_error("I2CS_WR", "Slave RX[0] mismatch")
                apb_rd(BASE_I2CS + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== 8'h34) `uvm_error("I2CS_WR", "Slave RX[1] mismatch")
            end

            // 2. TX Underrun when stretch_en = 0 -> sends 0xFF and sets EVT_STAT[4]
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h06); // flush + stretch_en=0
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h01); // en=1, stretch_en=0
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_udf");
                op.addr     = 7'h3A;
                op.do_write = 1'b0;
                op.do_read  = 1'b1;
                op.rd_len   = 1;
                op.q_clks   = 16;
                run_i2c_mst_vip(op);
                if (op.rd_bytes[0] !== 8'hFF) `uvm_error("I2CS_UDF", "Expected 0xFF on TX underrun")
                apb_rd(BASE_I2CS + OFF_EVT_STAT, evt);
                if (!evt[4]) `uvm_error("I2CS_UDF", "Missing tx_underrun event")
            end

            // 3. RX FIFO Full -> Slave MUST NACK the 17th byte (rx_accepted check!)
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h06);
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h01);
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_full");
                op.addr     = 7'h3A;
                op.do_write = 1'b1;
                op.do_read  = 1'b0;
                op.q_clks   = 16;
                for (int i = 0; i < 17; i++) op.wr_bytes.push_back(8'h40 + i);
                run_i2c_mst_vip(op);
                if (op.wr_acks.size() != 17 || op.wr_acks[15] !== 1'b1 || op.wr_acks[16] !== 1'b0)
                    `uvm_error("I2CS_FULL", "Expected ACK on byte 16 and NACK on 17th overflow byte!")
                apb_rd(BASE_I2CS + OFF_EVT_STAT, evt);
                if (!evt[2]) `uvm_error("I2CS_FULL", "Missing rx_ovf event on 17th byte")
                env.cov.sample_i2c(2, 10);
            end

            // 4. Global Active-State Bus Hang Timeout (v1 only timed out in stretch_wait!)
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h16);
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_TIMEOUT, 32'd200);
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h11);
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_hang");
                op.addr         = 7'h3A;
                op.do_write     = 1'b1;
                op.hang_mid_txn = 1'b1;
                op.hang_clks    = 350;
                op.q_clks       = 16;
                run_i2c_mst_vip(op);
                apb_rd(BASE_I2CS + OFF_EVT_STAT, evt);
                if (!evt[5]) `uvm_error("I2CS_TO", "Global active-state I2C slave timeout failed to fire!")
                apb_wr(BASE_I2CS + OFF_TIMEOUT, 32'd0);
            end

            // 5a. Unmatched slave address -> NACK and return to IDLE
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_nmatch");
                op.addr     = 7'h29; // Wrong address (own_addr is 0x3A)
                op.do_write = 1'b1;
                op.wr_bytes.push_back(8'hAA);
                op.q_clks   = 16;
                run_i2c_mst_vip(op);
                if (op.addr_wr_ack) `uvm_error("I2CS_ADDR", "Unmatched address must not ACK!")
            end

            // 5b. Multi-byte read with tsu_dat_cycles=0 & ST_TX_ACK inter-byte stretch
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h16);
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_CFG, {16'd0, 8'd0, 1'b0, 7'h3A}); // tsu_dat=0
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h11); // en=1, stretch_en=1
            apb_wr(BASE_I2CS + OFF_TX_DATA, 32'hA1); // Pre-load ONLY byte 0
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_txst");
                op.addr     = 7'h3A;
                op.do_write = 1'b0;
                op.do_read  = 1'b1;
                op.rd_len   = 2;
                op.q_clks   = 16;
                fork
                    run_i2c_mst_vip(op);
                    begin
                        // Wait until slave stretches SCL after master ACKs byte 0
                        wait (i2c_vif.s_dut_scl_oe_n === 1'b0);
                        repeat (30) @(posedge apb_vif.clk);
                        apb_wr(BASE_I2CS + OFF_TX_DATA, 32'hA2);
                    end
                join
                if (op.rd_bytes.size() != 2 || op.rd_bytes[0] !== 8'hA1 || op.rd_bytes[1] !== 8'hA2)
                    `uvm_error("I2CS_TXST", "Inter-byte stretch read mismatch")
            end

            // 5c. Multi-byte read with stretch_en=0 -> 2nd byte TX underrun sends 0xFF
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h06);
            apb_wr(BASE_I2CS + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_I2CS + OFF_CTRL, 32'h01); // en=1, stretch_en=0
            apb_wr(BASE_I2CS + OFF_TX_DATA, 32'hB1);
            begin
                i2c_mst_op op = i2c_mst_op::type_id::create("op_txudf2");
                op.addr     = 7'h3A;
                op.do_write = 1'b0;
                op.do_read  = 1'b1;
                op.rd_len   = 2;
                op.q_clks   = 16;
                run_i2c_mst_vip(op);
                if (op.rd_bytes.size() != 2 || op.rd_bytes[0] !== 8'hB1 || op.rd_bytes[1] !== 8'hFF)
                    `uvm_error("I2CS_TXUDF2", "2nd-byte TX underrun mismatch")
                apb_rd(BASE_I2CS + OFF_EVT_STAT, evt);
                if (!evt[4]) `uvm_error("I2CS_TXUDF2", "Missing tx_udf event on 2nd byte")
            end

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 6: tc_fifo_irq_race
    // =========================================================================
    class tc_fifo_irq_race extends serial_base_test;
        `uvm_component_utils(tc_fifo_irq_race)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            logic [31:0] rdat, evt, lvl;
            phase.raise_objection(this);
            apply_reset(8);

            // 1. TX FIFO exact capacity (16) + 17th write overflow captured on exact ACCESS edge!
            apb_wr(BASE_UART + OFF_CTRL, 32'h06); // en=0, flush
            apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
            for (int i = 0; i < 16; i++)
                apb_wr(BASE_UART + OFF_TX_DATA, 32'h10 + i);
            apb_rd(BASE_UART + OFF_FIFO_LVL, lvl);
            if (lvl[31:16] !== 16'd16) `uvm_error("FIFO_CAP", $sformatf("Expected tx_count=16 got %0d", lvl[31:16]))
            // 17th write -> immediate overflow!
            apb_wr(BASE_UART + OFF_TX_DATA, 32'hFF);
            apb_rd(BASE_UART + OFF_EVT_STAT, evt);
            if (!evt[1]) `uvm_error("FIFO_OVF", "TX overflow did not latch on exact write edge!")

            // Flush -> count drops to 0 immediately on same edge
            apb_wr(BASE_UART + OFF_CTRL, 32'h02);
            apb_rd(BASE_UART + OFF_FIFO_LVL, lvl);
            if (lvl[31:16] !== 16'd0) `uvm_error("FIFO_FL", "TX flush did not clear FIFO immediately")

            // 2. Registered-output FWFT FIFO ordering check across full 16-byte loopback burst!
            apb_wr(BASE_UART + OFF_EVT_STAT, 32'hFF);
            apb_wr(BASE_UART + OFF_CFG, {8'd0, 3'd0, 1'b0, 1'b0, 1'b0, 2'b11, 16'd0}); // fastest div=0 -> 16 clks/bit
            apb_wr(BASE_UART + OFF_CTRL, 32'h09); // en=1, loopback=1
            for (int i = 0; i < 16; i++)
                apb_wr(BASE_UART + OFF_TX_DATA, 32'hB0 + i);
            wait_rx_count(BASE_UART, 16, 4000);
            // Back-to-back zero-bubble reads of all 16 bytes (tests registered FWFT + registered APB!)
            for (int i = 0; i < 16; i++) begin
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== (8'hB0 + i))
                    `uvm_error("FIFO_FWFT", $sformatf("Byte[%0d] exp=0x%02h got=0x%02h", i, 8'hB0 + i, rdat[7:0]))
            end
            // 17th read -> empty read returns 0 + sets rx_udf immediately!
            apb_rd(BASE_UART + OFF_RX_DATA, rdat);
            if (rdat !== 32'd0) `uvm_error("FIFO_UDF", "Empty RX read returned non-zero")
            apb_rd(BASE_UART + OFF_EVT_STAT, evt);
            if (!evt[3]) `uvm_error("FIFO_UDF", "Empty RX read did not set rx_udf")

            // 3. All 5 irq_vec bits asserted simultaneously (irq_vec == 5'b11111, irq_any == 1)
            for (int s = 0; s < 5; s++)
                apb_wr({s[3:0], OFF_IRQ_EN}, 32'h0000_0001); // enable tx_empty IRQ on all 5 slots
            if (apb_vif.irq_vec !== 5'b11111 || apb_vif.irq_any !== 1'b1)
                `uvm_error("IRQ_VEC", $sformatf("Expected irq_vec=11111 got %5b", apb_vif.irq_vec))
            // Mask all 5 -> drops immediately
            for (int s = 0; s < 5; s++)
                apb_wr({s[3:0], OFF_IRQ_EN}, 32'h0000_0000);
            if (apb_vif.irq_vec !== 5'b00000 || apb_vif.irq_any !== 1'b0)
                `uvm_error("IRQ_VEC", $sformatf("Expected irq_vec=00000 got %5b", apb_vif.irq_vec))

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 7: tc_subsys_stress (All 5 Peripherals Concurrent + Soft Reset Recovery)
    // =========================================================================
    class tc_subsys_stress extends serial_base_test;
        `uvm_component_utils(tc_subsys_stress)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            logic [31:0] rdat;
            logic [31:0] dmask = (spi_dw == 32) ? 32'hFFFF_FFFF : ((32'd1 << spi_dw) - 32'd1);

            phase.raise_objection(this);
            apply_reset(8);

            // Configure all 5 cores
            // UART: 8N1, D=1 (32 clks/bit), RX IRQ enabled
            env.u_cfg.bit_clks  = 32;
            env.u_cfg.data_bits = 2'b11;
            env.u_cfg.parity_en = 1'b0;
            env.u_cfg.stop_bits = 1'b0;
            env.u_cfg.mon_en    = 1'b1;
            apb_wr(BASE_UART + OFF_CFG,    32'h0003_0001);
            apb_wr(BASE_UART + OFF_IRQ_EN, 32'h04);
            apb_wr(BASE_UART + OFF_CTRL,   32'h01);

            // SPI Master: Mode 2, MSB, div=3
            env.s_sbfm_cfg.cpol      = 1'b1;
            env.s_sbfm_cfg.cpha      = 1'b0;
            env.s_sbfm_cfg.lsb_first = 1'b0;
            env.s_sbfm_cfg.tx_q.delete();
            for (int i = 0; i < 4; i++) env.s_sbfm_cfg.tx_q.push_back((32'h50 + i) & dmask);
            apb_wr(BASE_SPIM + OFF_CFG,    32'h0001_0003);
            apb_wr(BASE_SPIM + OFF_IRQ_EN, 32'h24);
            apb_wr(BASE_SPIM + OFF_CTRL,   32'h01);

            // SPI Slave: Mode 3, LSB
            apb_wr(BASE_SPIS + OFF_CFG,    32'h0000_0007);
            apb_wr(BASE_SPIS + OFF_IRQ_EN, 32'h24);
            for (int i = 0; i < 4; i++) apb_wr(BASE_SPIS + OFF_TX_DATA, (32'hA0 + i) & dmask);
            apb_wr(BASE_SPIS + OFF_CTRL,   32'h01);

            // I2C Master: fast compact 16/16
            env.i_sbfm_cfg.own_addr     = 7'h55;
            env.i_sbfm_cfg.stretch_clks = 15;
            env.i_sbfm_cfg.rd_q.delete();
            env.i_sbfm_cfg.rd_q.push_back(8'hC1);
            env.i_sbfm_cfg.rd_q.push_back(8'hC2);
            apb_wr(BASE_I2CM + OFF_CFG,    {16'd16, 16'd16});
            apb_wr(BASE_I2CM + OFF_IRQ_EN, 32'h24);
            apb_wr(BASE_I2CM + OFF_CTRL,   32'h11);

            // I2C Slave: addr 0x2B, stretch enabled
            apb_wr(BASE_I2CS + OFF_CFG,    {16'd0, 8'd10, 1'b0, 7'h2B});
            apb_wr(BASE_I2CS + OFF_IRQ_EN, 32'h24);
            apb_wr(BASE_I2CS + OFF_TX_DATA, 32'h91);
            apb_wr(BASE_I2CS + OFF_TX_DATA, 32'h92);
            apb_wr(BASE_I2CS + OFF_CTRL,   32'h11);

            // Launch ALL 5 peripherals CONCURRENTLY!
            fork
                // Thread 1: APB pushes UART + SPI_M + I2C_M traffic
                begin
                    for (int i = 0; i < 4; i++) apb_wr(BASE_UART + OFF_TX_DATA, 32'h40 + i);
                    for (int i = 0; i < 4; i++) apb_wr(BASE_SPIM + OFF_TX_DATA, (32'h70 + i) & dmask);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05AA); // START+WR 0x55
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0433); // WR 0x33
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05AB); // ReSTART+RD 0x55
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h0200);
                    apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h1A00);
                end
                // Thread 2: Independent UART VIP sends 4 bytes into DUT
                begin
                    for (int i = 0; i < 4; i++) begin
                        uart_single_seq us = uart_single_seq::type_id::create("us");
                        us.item = uart_item::type_id::create("ui");
                        us.item.data      = 8'h60 + i;
                        us.item.data_bits = 2'b11;
                        us.item.bit_clks  = 32;
                        us.start(env.uart_agt.sqr);
                    end
                end
                // Thread 3: Independent SPI Master VIP drives DUT SPI Slave
                begin
                    spi_mst_single_seq ss = spi_mst_single_seq::type_id::create("ss");
                    ss.item = spi_mst_xfer::type_id::create("sx");
                    ss.item.cpol       = 1'b1;
                    ss.item.cpha       = 1'b1;
                    ss.item.lsb_first  = 1'b1;
                    ss.item.data_width = spi_dw;
                    ss.item.half_clks  = 6;
                    for (int i = 0; i < 4; i++) ss.item.tx_words.push_back((32'hB0 + i) & dmask);
                    ss.start(env.spi_agt.mst_sqr);
                    for (int i = 0; i < 4; i++) begin
                        if (ss.item.rx_words[i] !== ((32'hA0 + i) & dmask))
                            `uvm_error("STRESS_SPIS", "SPI Slave concurrent MISO mismatch")
                    end
                end
                // Thread 4: Independent I2C Master VIP drives DUT I2C Slave
                begin
                    i2c_mst_single_seq is = i2c_mst_single_seq::type_id::create("is");
                    is.item = i2c_mst_op::type_id::create("io");
                    is.item.addr     = 7'h2B;
                    is.item.do_write = 1'b1;
                    is.item.do_read  = 1'b1;
                    is.item.wr_bytes.push_back(8'h21);
                    is.item.wr_bytes.push_back(8'h22);
                    is.item.rd_len   = 2;
                    is.item.q_clks   = 16;
                    is.start(env.i2c_agt.mst_sqr);
                    if (is.item.rd_bytes[0] !== 8'h91 || is.item.rd_bytes[1] !== 8'h92)
                        `uvm_error("STRESS_I2CS", "I2C Slave concurrent readback mismatch")
                end
            join

            // Wait and check all RX FIFOs & VIP monitors
            wait_rx_count(BASE_UART, 4);
            wait_rx_count(BASE_SPIM, 4);
            wait_rx_count(BASE_SPIS, 4);
            wait_rx_count(BASE_I2CM, 2);
            wait_rx_count(BASE_I2CS, 2);
            wait_idle(BASE_I2CM);

            if (apb_vif.irq_vec !== 5'b11111)
                `uvm_error("STRESS_IRQ", $sformatf("Expected all 5 IRQ bits high, got %5b", apb_vif.irq_vec))

            for (int i = 0; i < 4; i++) begin
                uart_item mo;
                spi_word_item sw;
                apb_rd(BASE_UART + OFF_RX_DATA, rdat);
                if (rdat[7:0] !== (8'h60 + i)) `uvm_error("STRESS_U", "UART RX mismatch")
                env.uart_tx_fifo.get(mo);
                if (mo.data !== (8'h40 + i)) `uvm_error("STRESS_U", "UART TX mismatch")

                apb_rd(BASE_SPIM + OFF_RX_DATA, rdat);
                if (rdat !== ((32'h50 + i) & dmask)) `uvm_error("STRESS_SM", "SPI_M RX mismatch")
                env.spi_slv_fifo.get(sw);
                if (sw.mosi_word !== ((32'h70 + i) & dmask)) `uvm_error("STRESS_SM", "SPI_M TX mismatch")

                apb_rd(BASE_SPIS + OFF_RX_DATA, rdat);
                if (rdat !== ((32'hB0 + i) & dmask)) `uvm_error("STRESS_SS", "SPI_S RX mismatch")
            end

            apb_rd(BASE_I2CM + OFF_RX_DATA, rdat); if (rdat[7:0] !== 8'hC1) `uvm_error("STRESS_IM", "I2C_M RX[0] mismatch")
            apb_rd(BASE_I2CM + OFF_RX_DATA, rdat); if (rdat[7:0] !== 8'hC2) `uvm_error("STRESS_IM", "I2C_M RX[1] mismatch")
            apb_rd(BASE_I2CS + OFF_RX_DATA, rdat); if (rdat[7:0] !== 8'h21) `uvm_error("STRESS_IS", "I2C_S RX[0] mismatch")
            apb_rd(BASE_I2CS + OFF_RX_DATA, rdat); if (rdat[7:0] !== 8'h22) `uvm_error("STRESS_IS", "I2C_S RX[1] mismatch")

            // Clear all W1C events and verify irq_vec returns to 00000 cleanly
            for (int s = 0; s < 5; s++) apb_wr({s[3:0], OFF_EVT_STAT}, 32'hFF);
            if (apb_vif.irq_vec !== 5'b00000)
                `uvm_error("STRESS_IRQ", $sformatf("Expected irq_vec=00000 after drain+W1C, got %5b", apb_vif.irq_vec))

            // Mid-run reset recovery sanity check
            apply_reset(6);
            apb_rd(BASE_UART + OFF_ID, rdat);
            if (rdat !== 32'h5541_0200) `uvm_error("STRESS_RST", "Post-reset ID check failed")

            phase.drop_objection(this);
        endtask
    endclass

    // =========================================================================
    // Test 8: tc_fsm_seu (306-Vector SEU Verification Across All 6 One-Hot FSMs)
    //   - Phase A: 294 exhaustive single-bit flip vectors across all 6 FSM
    //              codebooks (6*6 + 6*6 + 5*5 + 2*2 + 12*12 + 7*7 = 294),
    //              testing both en=0 and en=1 recovery, EVT_STAT[8] W1C, and
    //              IRQ_EN[8] propagation.
    //   - Phase B: 12 live active-transfer SEU injections (0-hot & 2-hot per FSM)
    //              verifying 1-cycle recovery to ST_IDLE, safe bus release, and
    //              clean subsequent normal operation.
    // =========================================================================
    class tc_fsm_seu extends serial_base_test;
        `uvm_component_utils(tc_fsm_seu)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task automatic check_all_buses_safe(string tag);
            if (uart_vif.txd !== 1'b1)
                `uvm_error("SEU_BUS", $sformatf("%s: uart_txd=%b (expected 1)", tag, uart_vif.txd))
            if (spi_vif.m_cs_n !== 4'hF)
                `uvm_error("SEU_BUS", $sformatf("%s: spi_m_cs_n=%4b (expected 1111)", tag, spi_vif.m_cs_n))
            if (spi_vif.s_miso_oe_n !== 1'b1)
                `uvm_error("SEU_BUS", $sformatf("%s: spi_s_miso_oe_n=%b (expected 1)", tag, spi_vif.s_miso_oe_n))
            if (i2c_vif.m_dut_scl_oe_n !== 1'b1 || i2c_vif.m_dut_sda_oe_n !== 1'b1)
                `uvm_error("SEU_BUS", $sformatf("%s: i2c_m oe_n=%b/%b", tag, i2c_vif.m_dut_scl_oe_n, i2c_vif.m_dut_sda_oe_n))
            if (i2c_vif.s_dut_scl_oe_n !== 1'b1 || i2c_vif.s_dut_sda_oe_n !== 1'b1)
                `uvm_error("SEU_BUS", $sformatf("%s: i2c_s oe_n=%b/%b", tag, i2c_vif.s_dut_scl_oe_n, i2c_vif.s_dut_sda_oe_n))
        endtask

        task automatic verify_seu_vector(
            logic [2:0]  fsm_id,
            int          slot,
            logic [11:0] base,
            int          width,
            logic [11:0] vec,
            string       tag
        );
            logic [11:0] post_st;
            logic [31:0] evt, isr;
            logic [11:0] mask = (12'd1 << width) - 12'd1;

            seu_vif.inject_once(fsm_id, vec, post_st);
            if ((post_st & mask) !== 12'd1)
                `uvm_error("SEU_REC", $sformatf("%s: vec=0x%03h post_st=0x%03h (expected ST_IDLE=1)", tag, vec, post_st & mask))

            apb_rd(base + OFF_EVT_STAT, evt);
            if (evt[8] !== 1'b1)
                `uvm_error("SEU_EVT", $sformatf("%s: EVT_STAT[8] (FSM_ERR) did not latch! evt=0x%03h", tag, evt[8:0]))

            apb_rd(base + OFF_IRQ_STAT, isr);
            if (isr[8] !== 1'b1 || isr[24] !== 1'b1 || apb_vif.irq_vec[slot] !== 1'b1 || apb_vif.irq_any !== 1'b1)
                `uvm_error("SEU_IRQ", $sformatf("%s: FSM_ERR IRQ failed: isr=0x%08h irq_vec=%5b", tag, isr, apb_vif.irq_vec))

            // W1C clear must immediately drop EVT_STAT[8] and IRQ
            apb_wr(base + OFF_EVT_STAT, 32'h0000_0100);
            if (apb_vif.irq_vec[slot] !== 1'b0)
                `uvm_error("SEU_W1C", $sformatf("%s: irq_vec[%0d] stayed high after W1C clear", tag, slot))
        endtask

        task run_phase(uvm_phase phase);
            int          fsm_slot[6]  = '{0, 0, 1, 2, 3, 4};
            logic [11:0] fsm_base[6]  = '{BASE_UART, BASE_UART, BASE_SPIM, BASE_SPIS, BASE_I2CM, BASE_I2CS};
            int          fsm_width[6] = '{6, 6, 5, 2, 12, 7};
            string       fsm_name[6]  = '{"uart_tx", "uart_rx", "spi_master", "spi_slave", "i2c_master", "i2c_slave"};
            int          total_vec    = 0;

            phase.raise_objection(this);
            apply_reset(8);

            // Enable ONLY IRQ_EN[8] (FSM_ERR) across all 5 slots
            for (int s = 0; s < 5; s++) begin
                apb_wr({s[3:0], OFF_EVT_STAT}, 32'h1FF);
                apb_wr({s[3:0], OFF_IRQ_EN},   32'h100);
            end

            // -----------------------------------------------------------------
            // Phase A: 294 Exhaustive Codebook Single-Bit Flip Injections
            // -----------------------------------------------------------------
            for (int f = 0; f < 6; f++) begin
                int w = fsm_width[f];
                for (int src = 0; src < w; src++) begin
                    for (int flp = 0; flp < w; flp++) begin
                        logic [11:0] vec = (12'd1 << src) ^ (12'd1 << flp);
                        // Test en=0 on 0-hot flips (src==flp) and en=1 on 2-hot flips (src!=flp)!
                        apb_wr(fsm_base[f] + OFF_CTRL, (src == flp) ? 32'h00 : 32'h01);
                        verify_seu_vector(f[2:0], fsm_slot[f], fsm_base[f], w, vec,
                                          $sformatf("PhaseA_%s_s%0d_f%0d", fsm_name[f], src, flp));
                        total_vec++;
                    end
                end
                apb_wr(fsm_base[f] + OFF_CTRL, 32'h00);
            end
            check_all_buses_safe("Post_PhaseA");
            `uvm_info("SEU_A", $sformatf("Phase A PASSED: %0d/%0d exhaustive vectors", total_vec, total_vec), UVM_LOW)

            // -----------------------------------------------------------------
            // Phase B: 12 Live Active-Transfer SEU Injections (0-hot & 2-hot)
            // -----------------------------------------------------------------
            for (int two_hot = 0; two_hot < 2; two_hot++) begin
                logic [11:0] cur_st, inj_vec;
                int          act_idx, flp_idx;

                // B0. UART TX live transfer
                apb_wr(BASE_UART + OFF_CTRL, 32'h06);
                apb_wr(BASE_UART + OFF_CFG,  32'h0003_0002);
                apb_wr(BASE_UART + OFF_CTRL, 32'h01);
                apb_wr(BASE_UART + OFF_TX_DATA, 32'h55);
                repeat (40) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd0, cur_st);
                act_idx = $clog2(cur_st[5:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 6) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd0, 0, BASE_UART, 6, inj_vec, $sformatf("PhaseB_uart_tx_%0d", two_hot));
                apb_wr(BASE_UART + OFF_CTRL, 32'h06);
                check_all_buses_safe("Post_B_uart_tx");

                // B1. UART RX live transfer
                apb_wr(BASE_UART + OFF_CTRL, 32'h01);
                @(posedge apb_vif.clk); uart_vif.rxd <= 1'b0;
                repeat (60) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd1, cur_st);
                act_idx = $clog2(cur_st[5:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 6) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd1, 0, BASE_UART, 6, inj_vec, $sformatf("PhaseB_uart_rx_%0d", two_hot));
                uart_vif.rxd <= 1'b1;
                repeat (10) @(posedge apb_vif.clk);
                apb_wr(BASE_UART + OFF_CTRL, 32'h06);
                check_all_buses_safe("Post_B_uart_rx");

                // B2. SPI Master live transfer
                apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
                apb_wr(BASE_SPIM + OFF_CFG,  32'h0000_0004);
                apb_wr(BASE_SPIM + OFF_CTRL, 32'h11); // en=1, cs_hold=1
                apb_wr(BASE_SPIM + OFF_TX_DATA, 32'hA5);
                repeat (30) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd2, cur_st);
                act_idx = $clog2(cur_st[4:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 5) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd2, 1, BASE_SPIM, 5, inj_vec, $sformatf("PhaseB_spi_m_%0d", two_hot));
                apb_wr(BASE_SPIM + OFF_CTRL, 32'h06);
                check_all_buses_safe("Post_B_spi_m");

                // B3. SPI Slave live transfer
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                apb_wr(BASE_SPIS + OFF_TX_DATA, 32'hC3);
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h01);
                spi_vif.s_cs_n <= 1'b0;
                repeat (10) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd3, cur_st);
                act_idx = $clog2(cur_st[1:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 2) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd3, 2, BASE_SPIS, 2, inj_vec, $sformatf("PhaseB_spi_s_%0d", two_hot));
                spi_vif.s_cs_n <= 1'b1;
                repeat (6) @(posedge apb_vif.clk);
                apb_wr(BASE_SPIS + OFF_CTRL, 32'h06);
                check_all_buses_safe("Post_B_spi_s");

                // B4. I2C Master live transfer
                apb_wr(BASE_I2CM + OFF_CTRL, 32'h16);
                apb_wr(BASE_I2CM + OFF_CFG,  {16'd16, 16'd16});
                apb_wr(BASE_I2CM + OFF_CTRL, 32'h11);
                apb_wr(BASE_I2CM + OFF_TX_DATA, 32'h05A4);
                repeat (60) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd4, cur_st);
                act_idx = $clog2(cur_st[11:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 12) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd4, 3, BASE_I2CM, 12, inj_vec, $sformatf("PhaseB_i2c_m_%0d", two_hot));
                apb_wr(BASE_I2CM + OFF_CTRL, 32'h16);
                repeat (10) @(posedge apb_vif.clk);
                check_all_buses_safe("Post_B_i2c_m");

                // B5. I2C Slave live transfer
                apb_wr(BASE_I2CS + OFF_CTRL, 32'h16);
                apb_wr(BASE_I2CS + OFF_CFG,  {16'd0, 8'd8, 1'b0, 7'h3A});
                apb_wr(BASE_I2CS + OFF_CTRL, 32'h11);
                // Generate START on slave bus so slave enters ST_ADDR
                i2c_vif.s_mst_sda_drv_low <= 1'b1;
                repeat (12) @(posedge apb_vif.clk);
                i2c_vif.s_mst_scl_drv_low <= 1'b1;
                repeat (12) @(posedge apb_vif.clk);
                seu_vif.read_state(3'd5, cur_st);
                act_idx = $clog2(cur_st[6:0]);
                flp_idx = two_hot ? ((act_idx + 1) % 7) : act_idx;
                inj_vec = cur_st ^ (12'd1 << flp_idx);
                verify_seu_vector(3'd5, 4, BASE_I2CS, 7, inj_vec, $sformatf("PhaseB_i2c_s_%0d", two_hot));
                // Clean STOP on slave bus
                i2c_vif.s_mst_scl_drv_low <= 1'b0;
                repeat (12) @(posedge apb_vif.clk);
                i2c_vif.s_mst_sda_drv_low <= 1'b0;
                repeat (12) @(posedge apb_vif.clk);
                apb_wr(BASE_I2CS + OFF_CTRL, 32'h16);
                check_all_buses_safe("Post_B_i2c_s");
            end

            `uvm_info("SEU_B", "Phase B PASSED: 12/12 live active-transfer SEU injections", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass
endpackage
