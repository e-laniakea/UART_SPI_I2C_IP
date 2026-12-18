`timescale 1ns/1ps
// =============================================================================
// Package: i2c_agent_pkg
// Purpose: Independent Open-Drain I2C VIP Agents:
//          1) i2c_slave_bfm: responds on Bus M to DUT I2C Master with ACK/NACK,
//             random/directed SCL clock stretching, and SDA stuck-low fault
//             injection for 9-pulse bus_clear testing.
//          2) i2c_peer_bfm: injects multi-master arbitration loss on Bus M
//             (TX data bit, Read-ACK NACK vs ACK, qphase=2 late pull-down,
//             STOP SDA-hold, and peer-busy bus ownership).
//          3) i2c_master_bfm: independently drives Bus S to test DUT I2C Slave
//             (START/ReSTART/STOP, multi-byte W/R, stretch waiting, RX-full
//             NACK checking, and bus-hang timeout testing).
// =============================================================================
package i2c_agent_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class i2c_byte_item extends uvm_sequence_item;
        bit         is_read;   // 0 = master->slave write, 1 = slave->master read
        logic [6:0] addr;
        logic [7:0] data;
        bit         acked;

        `uvm_object_utils_begin(i2c_byte_item)
            `uvm_field_int(is_read, UVM_ALL_ON)
            `uvm_field_int(addr,    UVM_ALL_ON)
            `uvm_field_int(data,    UVM_ALL_ON)
            `uvm_field_int(acked,   UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "i2c_byte_item");
            super.new(name);
        endfunction
    endclass

    class i2c_slave_bfm_cfg extends uvm_object;
        `uvm_object_utils(i2c_slave_bfm_cfg)
        bit          en             = 1'b1;
        logic [6:0]  own_addr       = 7'h50;
        bit          nack_addr      = 1'b0;
        int          nack_wr_idx    = -1;  // NACK this 0-based write byte index
        int unsigned stretch_clks   = 0;   // Hold SCL low after 8th fall
        logic [7:0]  rd_q[$];
        logic [7:0]  default_rd     = 8'h5A;

        // Bus-clear stuck-SDA fault mode
        bit          stuck_sda_mode = 1'b0;
        int unsigned stuck_pulses   = 0;   // Release SDA after this many SCL rises (0=stay stuck)

        function new(string name = "i2c_slave_bfm_cfg");
            super.new(name);
        endfunction
    endclass

    // External Open-Drain I2C Slave BFM on Bus M (DUT I2C Master)
    class i2c_slave_bfm extends uvm_component;
        `uvm_component_utils(i2c_slave_bfm)
        virtual i2c_if    vif;
        i2c_slave_bfm_cfg cfg;
        uvm_analysis_port #(i2c_byte_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual i2c_if)::get(this, "", "i2c_vif", vif))
                `uvm_fatal("I2C_SBFM", "Missing i2c_vif")
            if (!uvm_config_db#(i2c_slave_bfm_cfg)::get(this, "", "i2c_sbfm_cfg", cfg))
                `uvm_fatal("I2C_SBFM", "Missing i2c_sbfm_cfg")
        endfunction

        task automatic run_stuck_mode();
            int unsigned rises = 0;
            vif.m_slv_scl_drv_low <= 1'b0;
            vif.m_slv_sda_drv_low <= 1'b1; // Pull SDA stuck low
            while (cfg.stuck_sda_mode) begin
                @(posedge vif.m_scl_bus or negedge cfg.stuck_sda_mode);
                if (!cfg.stuck_sda_mode) break;
                rises++;
                if ((cfg.stuck_pulses > 0) && (rises >= cfg.stuck_pulses)) begin
                    @(negedge vif.m_scl_bus);
                    vif.m_slv_sda_drv_low <= 1'b0;
                    cfg.stuck_sda_mode = 1'b0;
                    break;
                end
            end
            vif.m_slv_sda_drv_low <= 1'b0;
        endtask

        // Safe IEEE 1800 fork isolation helper (never uses disable <named_block>)
        task automatic wait_bit_or_cond(output bit got_bit, output logic bit_val,
                                        output bit got_stop, output bit got_restart);
            got_bit = 1'b0; bit_val = 1'b1; got_stop = 1'b0; got_restart = 1'b0;
            fork
                begin
                    fork
                        begin
                            @(posedge vif.m_scl_bus);
                            bit_val = vif.m_sda_bus;
                            got_bit = 1'b1;
                        end
                        begin
                            @(posedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                            got_stop = 1'b1;
                        end
                        begin
                            @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                            got_restart = 1'b1;
                        end
                    join_any
                    disable fork;
                end
            join
        endtask

        task automatic wait_stop_or_restart(output bit got_stop, output bit got_restart);
            got_stop = 1'b0; got_restart = 1'b0;
            fork
                begin
                    fork
                        begin
                            @(posedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                            got_stop = 1'b1;
                        end
                        begin
                            @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                            got_restart = 1'b1;
                        end
                    join_any
                    disable fork;
                end
            join
        endtask

        task run_phase(uvm_phase phase);
            vif.m_slv_scl_drv_low <= 1'b0;
            vif.m_slv_sda_drv_low <= 1'b0;

            forever begin
                if (cfg.stuck_sda_mode) begin
                    run_stuck_mode();
                    continue;
                end

                // Wait for START (SDA falling while SCL high) or stuck_sda_mode
                @(negedge vif.m_sda_bus or posedge cfg.stuck_sda_mode);
                if (cfg.stuck_sda_mode) continue;
                if (!cfg.en || (vif.m_scl_bus !== 1'b1)) continue;

                // Handle transaction (may contain ReSTARTs) until STOP
                begin : b_txn
                    bit stop_seen = 1'b0;
                    bit restart_seen = 1'b1;

                    while (!stop_seen && restart_seen && !cfg.stuck_sda_mode) begin
                        logic [7:0] addr_byte = 8'd0;
                        bit         rw;
                        bit         matched;
                        int         wr_idx = 0;
                        restart_seen = 1'b0;

                        // Receive 8-bit address + R/W
                        for (int b = 7; b >= 0; b--) begin
                            bit gb; logic bv;
                            wait_bit_or_cond(gb, bv, stop_seen, restart_seen);
                            if (stop_seen || restart_seen) break;
                            addr_byte[b] = bv;
                        end
                        if (stop_seen || restart_seen) continue;

                        rw      = addr_byte[0];
                        matched = (addr_byte[7:1] == cfg.own_addr) && !cfg.nack_addr;
                        `uvm_info("I2C_SBFM", $sformatf("Addr=0x%02h rw=%b matched=%b stretch=%0d",
                                  addr_byte, rw, matched, cfg.stretch_clks), UVM_HIGH)

                        // 8th SCL fall -> optionally stretch + drive ACK/NACK
                        @(negedge vif.m_scl_bus);
                        if (matched && cfg.stretch_clks > 0) begin
                            vif.m_slv_scl_drv_low <= 1'b1;
                            repeat (cfg.stretch_clks) @(posedge vif.clk);
                            vif.m_slv_sda_drv_low <= 1'b1;
                            repeat (4) @(posedge vif.clk);
                            vif.m_slv_scl_drv_low <= 1'b0;
                        end else begin
                            vif.m_slv_sda_drv_low <= matched ? 1'b1 : 1'b0;
                        end

                        // 9th SCL fall -> release ACK
                        @(negedge vif.m_scl_bus);
                        vif.m_slv_sda_drv_low <= 1'b0;

                        if (!matched) begin
                            wait_stop_or_restart(stop_seen, restart_seen);
                            continue;
                        end

                        if (!rw) begin
                            // Master Write bytes
                            forever begin
                                logic [7:0] rx_b = 8'd0;
                                for (int b = 7; b >= 0; b--) begin
                                    bit gb; logic bv;
                                    wait_bit_or_cond(gb, bv, stop_seen, restart_seen);
                                    if (stop_seen || restart_seen) break;
                                    rx_b[b] = bv;
                                end
                                if (stop_seen || restart_seen) break;

                                @(negedge vif.m_scl_bus);
                                begin
                                    bit ack_it = (cfg.nack_wr_idx < 0) || (wr_idx != cfg.nack_wr_idx);
                                    i2c_byte_item it = i2c_byte_item::type_id::create("i2c_m_wr");
                                    it.is_read = 1'b0;
                                    it.addr    = addr_byte[7:1];
                                    it.data    = rx_b;
                                    it.acked   = ack_it;
                                    ap.write(it);
                                    wr_idx++;

                                    if (cfg.stretch_clks > 0) begin
                                        vif.m_slv_scl_drv_low <= 1'b1;
                                        repeat (cfg.stretch_clks) @(posedge vif.clk);
                                        vif.m_slv_sda_drv_low <= ack_it ? 1'b1 : 1'b0;
                                        repeat (4) @(posedge vif.clk);
                                        vif.m_slv_scl_drv_low <= 1'b0;
                                    end else begin
                                        vif.m_slv_sda_drv_low <= ack_it ? 1'b1 : 1'b0;
                                    end
                                    @(negedge vif.m_scl_bus);
                                    vif.m_slv_sda_drv_low <= 1'b0;
                                end
                            end
                        end else begin
                            // Master Read bytes
                            forever begin
                                logic [7:0] tx_b = (cfg.rd_q.size() > 0) ? cfg.rd_q.pop_front() : cfg.default_rd;
                                bit         m_nack;

                                if (cfg.stretch_clks > 0) begin
                                    vif.m_slv_scl_drv_low <= 1'b1;
                                    repeat (cfg.stretch_clks) @(posedge vif.clk);
                                    vif.m_slv_sda_drv_low <= ~tx_b[7];
                                    repeat (4) @(posedge vif.clk);
                                    vif.m_slv_scl_drv_low <= 1'b0;
                                end else begin
                                    vif.m_slv_sda_drv_low <= ~tx_b[7];
                                end

                                for (int b = 7; b >= 0; b--) begin
                                    vif.m_slv_sda_drv_low <= ~tx_b[b];
                                    fork
                                        begin
                                            fork
                                                @(negedge vif.m_scl_bus);
                                                begin
                                                    @(posedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                                                    stop_seen = 1'b1;
                                                end
                                            join_any
                                            disable fork;
                                        end
                                    join
                                    if (stop_seen) break;
                                end
                                vif.m_slv_sda_drv_low <= 1'b0; // Release for master ACK/NACK
                                if (stop_seen) break;

                                @(posedge vif.m_scl_bus);
                                m_nack = (vif.m_sda_bus === 1'b1);
                                begin
                                    i2c_byte_item it = i2c_byte_item::type_id::create("i2c_m_rd");
                                    it.is_read = 1'b1;
                                    it.addr    = addr_byte[7:1];
                                    it.data    = tx_b;
                                    it.acked   = !m_nack;
                                    ap.write(it);
                                end

                                if (m_nack) begin
                                    @(negedge vif.m_scl_bus);
                                    wait_stop_or_restart(stop_seen, restart_seen);
                                    break;
                                end else begin
                                    @(negedge vif.m_scl_bus);
                                end
                            end
                        end
                    end
                end
                vif.m_slv_scl_drv_low <= 1'b0;
                vif.m_slv_sda_drv_low <= 1'b0;
            end
        endtask
    endclass

    // Peer-Master Arbitration & Bus-Ownership Collision Injector on Bus M
    typedef enum {
        PEER_IDLE,
        PEER_ARB_TX_BIT,         // Pull SDA low on target bit index (where DUT sends 1)
        PEER_ARB_RX_ACK,         // Pull SDA low on 9th bit of read (peer ACK beats DUT NACK)
        PEER_ARB_QPHASE2,        // Pull SDA low late during SCL high (qphase=2!)
        PEER_ARB_RX_ACK_Q2,      // Pull SDA low late in qphase=2 of ST_RX_ACK
        PEER_ARB_STOP_HOLD,      // Hold SDA low when DUT releases SDA for STOP
        PEER_HOLD_BUS_BUSY,      // Issue peer START, hold bus busy for N cycles, then STOP
        PEER_CLK_SYNC,           // Pull SCL low early in qphase=1 and qphase=2 (clock sync)
        PEER_START_SCL_LOW,      // Pull SCL low briefly during ST_START_A
        PEER_RESTART,            // Peer generates ReSTART while DUT waits in ST_START_A
        PEER_HOLD_SDA_RAW        // Hold SDA low immediately for hold_clks cycles
    } i2c_peer_mode_e;

    class i2c_peer_req extends uvm_sequence_item;
        i2c_peer_mode_e mode         = PEER_IDLE;
        int unsigned    target_bit   = 0;   // 0..7 bit index (0=MSB)
        int unsigned    q2_delay_clk = 18;  // Clks after SCL rise to pull SDA low in qphase=2
        int unsigned    hold_clks    = 200;

        `uvm_object_utils(i2c_peer_req)
        function new(string name = "i2c_peer_req");
            super.new(name);
        endfunction
    endclass

    class i2c_peer_drv extends uvm_driver #(i2c_peer_req);
        `uvm_component_utils(i2c_peer_drv)
        virtual i2c_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual i2c_if)::get(this, "", "i2c_vif", vif))
                `uvm_fatal("I2C_PEER", "Missing i2c_vif")
        endfunction

        task run_phase(uvm_phase phase);
            i2c_peer_req req;
            vif.m_peer_scl_drv_low <= 1'b0;
            vif.m_peer_sda_drv_low <= 1'b0;

            forever begin
                seq_item_port.get_next_item(req);
                case (req.mode)
                    PEER_ARB_TX_BIT: begin
                        // Wait for DUT START -> first SCL fall -> skip target_bit clocks
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        repeat (req.target_bit) @(negedge vif.m_scl_bus);
                        // Drive SDA low throughout this bit so DUT sending 1 loses arbitration
                        vif.m_peer_sda_drv_low <= 1'b1;
                        @(posedge vif.m_scl_bus);
                        repeat (req.hold_clks) @(posedge vif.clk);
                        // Finish cleanly with STOP so bus returns idle
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_ARB_QPHASE2: begin
                        // Wait for DUT START -> target bit SCL rise -> pull SDA low in qphase=2
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        repeat (req.target_bit) @(negedge vif.m_scl_bus);
                        @(posedge vif.m_scl_bus);
                        repeat (req.q2_delay_clk) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (req.hold_clks) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_ARB_RX_ACK: begin
                        // After START + Read addr (8 bits + 1 ACK = 9 falls) + Read byte (8 falls), pull ACK low!
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        repeat (9) @(negedge vif.m_scl_bus); // 8 addr bits + ACK
                        repeat (8) @(negedge vif.m_scl_bus); // 8 read data bits
                        // On 9th bit (Master Read-ACK where DUT tries NACK=1), peer drives ACK=0!
                        vif.m_peer_sda_drv_low <= 1'b1;
                        @(posedge vif.m_scl_bus);
                        repeat (req.hold_clks) @(posedge vif.clk);
                        // Peer won the bus: finish reading the next slave byte, send NACK, then STOP!
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0; // Release ACK so slave shifts byte 2
                        repeat (9) begin
                            repeat (20) @(posedge vif.clk);
                            vif.m_peer_scl_drv_low <= 1'b0;
                            repeat (20) @(posedge vif.clk);
                            vif.m_peer_scl_drv_low <= 1'b1;
                        end
                        // Generate clean STOP
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_ARB_STOP_HOLD: begin
                        // Wait for addr+ACK (9 clocks), then hold SDA low during STOP
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        repeat (9) @(negedge vif.m_scl_bus);
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (req.hold_clks) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_HOLD_BUS_BUSY: begin
                        // Issue peer START, hold SCL low so bus is owned by peer, then STOP
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (30) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (req.hold_clks) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                        repeat (30) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                        repeat (30) @(posedge vif.clk);
                    end

                    PEER_ARB_RX_ACK_Q2: begin
                        // After START + Read addr (9 falls) + Read byte (8 falls), pull SDA low in qphase=2!
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        repeat (9) @(negedge vif.m_scl_bus);
                        repeat (8) @(negedge vif.m_scl_bus);
                        @(posedge vif.m_scl_bus);
                        repeat (req.q2_delay_clk) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (req.hold_clks) @(posedge vif.clk);
                        // Peer finishes reading next byte + NACK + STOP so slave releases bus
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                        repeat (9) begin
                            repeat (20) @(posedge vif.clk);
                            vif.m_peer_scl_drv_low <= 1'b0;
                            repeat (20) @(posedge vif.clk);
                            vif.m_peer_scl_drv_low <= 1'b1;
                        end
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_CLK_SYNC: begin
                        // Bit 0: pull SCL low early in qphase=1 (8 clks after SCL rise -> peer_fall in qphase=1)
                        // Bit 1: pull SCL low late in qphase=2 (18 clks after SCL rise -> peer_fall in qphase=2)
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        @(negedge vif.m_scl_bus);
                        @(posedge vif.m_scl_bus);
                        repeat (8) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (16) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;

                        @(posedge vif.m_scl_bus);
                        repeat (18) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (16) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                    end

                    PEER_START_SCL_LOW: begin
                        // Wait for START (SDA falls while SCL high), then pull SCL low during t_sta!
                        @(negedge vif.m_sda_bus iff (vif.m_scl_bus === 1'b1));
                        repeat (10) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                    end

                    PEER_RESTART: begin
                        // Wait for DUT to release SCL for ReSTART (from ST_HOLD), hold SCL low briefly,
                        // release SCL then drop SDA (peer ReSTART while DUT is waiting in ST_START_A!)
                        vif.m_peer_scl_drv_low <= 1'b1;
                        repeat (40) @(posedge vif.clk);
                        vif.m_peer_scl_drv_low <= 1'b0;
                        repeat (10) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (20) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    PEER_HOLD_SDA_RAW: begin
                        vif.m_peer_sda_drv_low <= 1'b1;
                        repeat (req.hold_clks) @(posedge vif.clk);
                        vif.m_peer_sda_drv_low <= 1'b0;
                    end

                    default: ;
                endcase
                seq_item_port.item_done();
            end
        endtask
    endclass

    // External I2C Master BFM driving Bus S (DUT I2C Slave)
    class i2c_mst_op extends uvm_sequence_item;
        logic [6:0]  addr;
        bit          do_write;
        bit          do_read;
        logic [7:0]  wr_bytes[$];
        int unsigned rd_len       = 0;
        int unsigned q_clks       = 20;
        bit          hang_mid_txn = 1'b0; // Stall mid-frame to trigger slave timeout
        int unsigned hang_clks    = 400;

        // Observed results
        bit          addr_wr_ack;
        bit          addr_rd_ack;
        bit          wr_acks[$];
        logic [7:0]  rd_bytes[$];
        bit          saw_stretch;

        `uvm_object_utils(i2c_mst_op)
        function new(string name = "i2c_mst_op");
            super.new(name);
        endfunction
    endclass

    class i2c_master_bfm_drv extends uvm_driver #(i2c_mst_op);
        `uvm_component_utils(i2c_master_bfm_drv)
        virtual i2c_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual i2c_if)::get(this, "", "i2c_vif", vif))
                `uvm_fatal("I2C_MBFM", "Missing i2c_vif")
        endfunction

        task automatic wait_clks(int unsigned n);
            repeat (n) @(posedge vif.clk);
        endtask

        task automatic wait_scl_high(output bit stretched);
            int cnt = 0;
            stretched = 1'b0;
            vif.s_mst_scl_drv_low <= 1'b0;
            #1;
            while (vif.s_scl_bus !== 1'b1) begin
                @(posedge vif.clk);
                cnt++;
                if (cnt > 2) stretched = 1'b1;
                if (cnt > 100000) begin
                    `uvm_error("I2C_MBFM", "Timeout waiting for DUT I2C Slave SCL stretch release")
                    break;
                end
            end
        endtask

        task automatic send_start(int unsigned q);
            vif.s_mst_sda_drv_low <= 1'b0;
            wait_clks(q);
            vif.s_mst_scl_drv_low <= 1'b0;
            wait_clks(q);
            vif.s_mst_sda_drv_low <= 1'b1; // SDA falls while SCL high
            wait_clks(q * 2);
            vif.s_mst_scl_drv_low <= 1'b1;
            wait_clks(q);
        endtask

        task automatic send_stop(int unsigned q);
            vif.s_mst_sda_drv_low <= 1'b1;
            wait_clks(q);
            vif.s_mst_scl_drv_low <= 1'b0;
            wait_clks(q * 2);
            vif.s_mst_sda_drv_low <= 1'b0; // SDA rises while SCL high
            wait_clks(q * 2);
        endtask

        task automatic tx_byte(logic [7:0] b, int unsigned q, output bit acked, output bit stretched);
            bit st;
            stretched = 1'b0;
            for (int i = 7; i >= 0; i--) begin
                vif.s_mst_sda_drv_low <= ~b[i];
                wait_clks(q);
                wait_scl_high(st);
                stretched |= st;
                wait_clks(q * 2);
                vif.s_mst_scl_drv_low <= 1'b1;
                wait_clks(q);
            end
            // ACK bit
            vif.s_mst_sda_drv_low <= 1'b0;
            wait_clks(q);
            wait_scl_high(st);
            stretched |= st;
            wait_clks(q);
            acked = (vif.s_sda_bus === 1'b0);
            wait_clks(q);
            vif.s_mst_scl_drv_low <= 1'b1;
            wait_clks(q);
        endtask

        task automatic rx_byte(bit send_nack, int unsigned q, output logic [7:0] b, output bit stretched);
            bit st;
            stretched = 1'b0;
            b = 8'd0;
            vif.s_mst_sda_drv_low <= 1'b0;
            for (int i = 7; i >= 0; i--) begin
                wait_clks(q);
                wait_scl_high(st);
                stretched |= st;
                wait_clks(q);
                b[i] = vif.s_sda_bus;
                wait_clks(q);
                vif.s_mst_scl_drv_low <= 1'b1;
                wait_clks(q);
            end
            // Master ACK (0) or NACK (1)
            vif.s_mst_sda_drv_low <= ~send_nack;
            wait_clks(q);
            wait_scl_high(st);
            stretched |= st;
            wait_clks(q * 2);
            vif.s_mst_scl_drv_low <= 1'b1;
            wait_clks(q);
            vif.s_mst_sda_drv_low <= 1'b0;
        endtask

        task run_phase(uvm_phase phase);
            i2c_mst_op req;
            vif.s_mst_scl_drv_low <= 1'b0;
            vif.s_mst_sda_drv_low <= 1'b0;

            forever begin
                bit ack, st;
                seq_item_port.get_next_item(req);
                req.wr_acks.delete();
                req.rd_bytes.delete();
                req.saw_stretch = 1'b0;
                req.addr_wr_ack = 1'b0;
                req.addr_rd_ack = 1'b0;

                if (req.do_write) begin
                    send_start(req.q_clks);
                    tx_byte({req.addr, 1'b0}, req.q_clks, ack, st);
                    req.addr_wr_ack = ack;
                    req.saw_stretch |= st;

                    if (req.hang_mid_txn) begin
                        wait_clks(req.hang_clks);
                        send_stop(req.q_clks);
                        seq_item_port.item_done();
                        continue;
                    end

                    if (ack) begin
                        foreach (req.wr_bytes[i]) begin
                            tx_byte(req.wr_bytes[i], req.q_clks, ack, st);
                            req.wr_acks.push_back(ack);
                            req.saw_stretch |= st;
                            if (!ack) break;
                        end
                    end
                end

                if (req.do_read) begin
                    // Issues START (if no prior write) or ReSTART (after write!)
                    send_start(req.q_clks);
                    tx_byte({req.addr, 1'b1}, req.q_clks, ack, st);
                    req.addr_rd_ack = ack;
                    req.saw_stretch |= st;
                    if (ack) begin
                        for (int i = 0; i < req.rd_len; i++) begin
                            logic [7:0] d;
                            bit is_last = (i == req.rd_len - 1);
                            rx_byte(is_last, req.q_clks, d, st);
                            req.rd_bytes.push_back(d);
                            req.saw_stretch |= st;
                        end
                    end
                end

                send_stop(req.q_clks);
                seq_item_port.item_done();
            end
        endtask
    endclass

    class i2c_agent extends uvm_agent;
        `uvm_component_utils(i2c_agent)
        i2c_slave_bfm                 slv_bfm;
        i2c_peer_drv                  peer_drv;
        uvm_sequencer #(i2c_peer_req) peer_sqr;
        i2c_master_bfm_drv            mst_drv;
        uvm_sequencer #(i2c_mst_op)   mst_sqr;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            slv_bfm  = i2c_slave_bfm::type_id::create("slv_bfm", this);
            peer_drv = i2c_peer_drv::type_id::create("peer_drv", this);
            peer_sqr = uvm_sequencer#(i2c_peer_req)::type_id::create("peer_sqr", this);
            mst_drv  = i2c_master_bfm_drv::type_id::create("mst_drv", this);
            mst_sqr  = uvm_sequencer#(i2c_mst_op)::type_id::create("mst_sqr", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            peer_drv.seq_item_port.connect(peer_sqr.seq_item_export);
            mst_drv.seq_item_port.connect(mst_sqr.seq_item_export);
        endfunction
    endclass
endpackage
