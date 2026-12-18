`timescale 1ns/1ps
// =============================================================================
// Package: spi_agent_pkg
// Purpose: Independent SPI VIP Agents:
//          1) spi_slave_bfm: responds independently to DUT SPI Master pins
//             (all 4 modes, 8/16/32b, MSB/LSB, arbitrary CS-hold bursts).
//          2) spi_master_bfm: independently drives DUT SPI Slave pins
//             (all 4 modes, 8/16/32b, MSB/LSB, premature CS abort & CS hang).
// =============================================================================
package spi_agent_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class spi_word_item extends uvm_sequence_item;
        logic [31:0] mosi_word;
        logic [31:0] miso_word;
        int unsigned cs_idx;
        int unsigned data_width;

        `uvm_object_utils_begin(spi_word_item)
            `uvm_field_int(mosi_word,  UVM_ALL_ON)
            `uvm_field_int(miso_word,  UVM_ALL_ON)
            `uvm_field_int(cs_idx,     UVM_ALL_ON)
            `uvm_field_int(data_width, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "spi_word_item");
            super.new(name);
        endfunction
    endclass

    class spi_slave_bfm_cfg extends uvm_object;
        `uvm_object_utils(spi_slave_bfm_cfg)
        bit          en         = 1'b1;
        bit          cpol       = 1'b0;
        bit          cpha       = 1'b0;
        bit          lsb_first  = 1'b0;
        int unsigned data_width = 8;
        logic [31:0] tx_q[$];
        logic [31:0] default_tx = 32'hA5A5_A5A5;

        function new(string name = "spi_slave_bfm_cfg");
            super.new(name);
        endfunction
    endclass

    // External SPI Slave BFM attached to DUT SPI Master pins (m_cs_n/m_sclk/m_mosi/m_miso)
    class spi_slave_bfm extends uvm_component;
        `uvm_component_utils(spi_slave_bfm)
        virtual spi_if #(4) vif;
        spi_slave_bfm_cfg   cfg;
        uvm_analysis_port #(spi_word_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual spi_if #(4))::get(this, "", "spi_vif", vif))
                `uvm_fatal("SPI_SBFM", "Missing spi_vif")
            if (!uvm_config_db#(spi_slave_bfm_cfg)::get(this, "", "spi_sbfm_cfg", cfg))
                `uvm_fatal("SPI_SBFM", "Missing spi_sbfm_cfg")
        endfunction

        function int active_cs_idx();
            for (int i = 0; i < 4; i++) begin
                if (vif.m_cs_n[i] === 1'b0) return i;
            end
            return -1;
        endfunction

        task run_phase(uvm_phase phase);
            int          cs_id;
            logic [31:0] cur_tx, cur_rx;
            int          bit_i;
            logic        prev_sclk;

            vif.m_miso <= 1'b1;

            forever begin
                // Wait for any CS asserted low (direct signal sensitivity)
                wait (cfg.en && (vif.m_cs_n !== 4'hF));
                cs_id     = active_cs_idx();
                prev_sclk = vif.m_sclk;
                bit_i     = 0;
                cur_rx    = 32'd0;
                cur_tx    = (cfg.tx_q.size() > 0) ? cfg.tx_q[0] : cfg.default_tx;
                begin : b_active
                    bit word_popped = 1'b0;

                    // CPHA=0: drive first bit immediately on CS assertion
                    if (!cfg.cpha) begin
                        vif.m_miso <= cfg.lsb_first ? cur_tx[0] : cur_tx[cfg.data_width-1];
                    end

                    while (active_cs_idx() == cs_id) begin
                        @(posedge vif.clk or negedge vif.clk or vif.m_sclk or vif.m_cs_n);
                        if (active_cs_idx() != cs_id) break;

                        // Refresh peeked word while idle at bit 0 under held CS (before first sample edge)
                        if (!word_popped && (bit_i == 0) && !cfg.cpha && (cfg.tx_q.size() > 0) && (cur_tx !== cfg.tx_q[0])) begin
                            cur_tx = cfg.tx_q[0];
                            vif.m_miso <= cfg.lsb_first ? cur_tx[0] : cur_tx[cfg.data_width-1];
                        end

                        if (vif.m_sclk !== prev_sclk) begin
                            bit is_rise = (prev_sclk === 1'b0 && vif.m_sclk === 1'b1);
                            bit is_fall = (prev_sclk === 1'b1 && vif.m_sclk === 1'b0);
                            bit lead    = cfg.cpol ? is_fall : is_rise;
                            bit trail   = cfg.cpol ? is_rise : is_fall;
                            bit samp    = cfg.cpha ? trail : lead;
                            bit shift   = cfg.cpha ? lead  : trail;
                            prev_sclk   = vif.m_sclk;

                            if (shift) begin
                                if (cfg.cpha) begin
                                    if (bit_i == 0 && !word_popped) begin
                                        cur_tx = (cfg.tx_q.size() > 0) ? cfg.tx_q[0] : cfg.default_tx;
                                    end
                                    vif.m_miso <= cfg.lsb_first ? cur_tx[bit_i] : cur_tx[cfg.data_width - 1 - bit_i];
                                end else begin
                                    if (bit_i == cfg.data_width) begin
                                        bit_i       = 0;
                                        cur_rx      = 32'd0;
                                        word_popped = 1'b0;
                                        cur_tx      = (cfg.tx_q.size() > 0) ? cfg.tx_q[0] : cfg.default_tx;
                                        vif.m_miso <= cfg.lsb_first ? cur_tx[0] : cur_tx[cfg.data_width-1];
                                    end else begin
                                        vif.m_miso <= cfg.lsb_first ? cur_tx[bit_i] : cur_tx[cfg.data_width - 1 - bit_i];
                                    end
                                end
                            end

                            if (samp) begin
                                if (bit_i == 0 && !word_popped) begin
                                    if (cfg.tx_q.size() > 0) void'(cfg.tx_q.pop_front());
                                    word_popped = 1'b1;
                                end
                                if (cfg.lsb_first)
                                    cur_rx[bit_i] = vif.m_mosi;
                                else
                                    cur_rx[cfg.data_width - 1 - bit_i] = vif.m_mosi;
                                bit_i++;
                                if (bit_i == cfg.data_width) begin
                                    spi_word_item it = spi_word_item::type_id::create("sbfm_word");
                                    it.mosi_word  = cur_rx;
                                    it.miso_word  = cur_tx;
                                    it.cs_idx     = cs_id;
                                    it.data_width = cfg.data_width;
                                    ap.write(it);

                                    if (cfg.cpha) begin
                                        bit_i       = 0;
                                        cur_rx      = 32'd0;
                                        word_popped = 1'b0;
                                        cur_tx      = (cfg.tx_q.size() > 0) ? cfg.tx_q[0] : cfg.default_tx;
                                    end
                                end
                            end
                        end
                    end
                end
                vif.m_miso <= 1'b1;
            end
        endtask
    endclass

    // External SPI Master BFM transaction driving DUT SPI Slave pins
    class spi_mst_xfer extends uvm_sequence_item;
        bit          cpol       = 1'b0;
        bit          cpha       = 1'b0;
        bit          lsb_first  = 1'b0;
        int unsigned data_width = 8;
        int unsigned half_clks  = 6;   // >= 6 for synced SPI slave round-trip
        logic [31:0] tx_words[$];
        logic [31:0] rx_words[$];
        int          abort_after_bits = -1; // >=0 triggers premature CS release mid-word
        int unsigned extra_cs_hold_clks = 0; // >0 holds CS low to test slave CS timeout

        `uvm_object_utils(spi_mst_xfer)
        function new(string name = "spi_mst_xfer");
            super.new(name);
        endfunction
    endclass

    class spi_master_bfm_drv extends uvm_driver #(spi_mst_xfer);
        `uvm_component_utils(spi_master_bfm_drv)
        virtual spi_if #(4) vif;
        uvm_analysis_port #(spi_word_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual spi_if #(4))::get(this, "", "spi_vif", vif))
                `uvm_fatal("SPI_MBFM", "Missing spi_vif")
        endfunction

        task automatic wait_clks(int unsigned n);
            repeat (n) @(posedge vif.clk);
        endtask

        task run_phase(uvm_phase phase);
            spi_mst_xfer req;
            vif.s_cs_n <= 1'b1;
            vif.s_sclk <= 1'b0;
            vif.s_mosi <= 1'b0;

            forever begin
                seq_item_port.get_next_item(req);
                req.rx_words.delete();

                // Settle idle CPOL with CS high
                vif.s_cs_n <= 1'b1;
                vif.s_sclk <= req.cpol;
                wait_clks(req.half_clks);

                // Assert CS low
                vif.s_cs_n <= 1'b0;
                if (!req.cpha && req.tx_words.size() > 0) begin
                    vif.s_mosi <= req.lsb_first ? req.tx_words[0][0] : req.tx_words[0][req.data_width-1];
                end
                wait_clks(req.half_clks * 2); // Ensure slave CS synchronizer settles

                begin : b_words
                    bit aborted = 1'b0;
                    foreach (req.tx_words[w]) begin
                        logic [31:0] txw = req.tx_words[w];
                        logic [31:0] rxw = 32'd0;
                        int total_bits = (req.abort_after_bits >= 0) ? req.abort_after_bits : req.data_width;

                        for (int b = 0; b < total_bits; b++) begin
                            int idx = req.lsb_first ? b : (req.data_width - 1 - b);
                            if (!req.cpha) begin
                                vif.s_mosi <= txw[idx];
                                wait_clks(req.half_clks);
                                // Leading edge: sample MISO
                                vif.s_sclk <= ~req.cpol;
                                #1;
                                rxw[idx] = vif.s_miso_pin;
                                wait_clks(req.half_clks);
                                // Trailing edge
                                vif.s_sclk <= req.cpol;
                            end else begin
                                // Leading edge: drive MOSI
                                vif.s_sclk <= ~req.cpol;
                                vif.s_mosi <= txw[idx];
                                wait_clks(req.half_clks);
                                // Trailing edge: sample MISO
                                vif.s_sclk <= req.cpol;
                                #1;
                                rxw[idx] = vif.s_miso_pin;
                                wait_clks(req.half_clks);
                            end
                        end

                        if (req.abort_after_bits >= 0) begin
                            aborted = 1'b1;
                            break;
                        end

                        req.rx_words.push_back(rxw);
                        begin
                            spi_word_item it = spi_word_item::type_id::create("mbfm_word");
                            it.mosi_word  = txw;
                            it.miso_word  = rxw;
                            it.cs_idx     = 0;
                            it.data_width = req.data_width;
                            ap.write(it);
                        end
                    end

                    if (req.extra_cs_hold_clks > 0) begin
                        wait_clks(req.extra_cs_hold_clks);
                    end else if (!aborted) begin
                        wait_clks(req.half_clks);
                    end
                end

                // Deassert CS and verify immediate raw-CS MISO release
                vif.s_cs_n <= 1'b1;
                #1;
                if (vif.s_miso_oe_n !== 1'b1)
                    `uvm_error("SPI_MBFM", "DUT SPI Slave failed immediate raw-CS MISO tri-state release!")
                wait_clks(req.half_clks);

                seq_item_port.item_done();
            end
        endtask
    endclass

    class spi_agent extends uvm_agent;
        `uvm_component_utils(spi_agent)
        spi_slave_bfm                slv_bfm;
        spi_master_bfm_drv           mst_drv;
        uvm_sequencer #(spi_mst_xfer) mst_sqr;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            slv_bfm = spi_slave_bfm::type_id::create("slv_bfm", this);
            mst_drv = spi_master_bfm_drv::type_id::create("mst_drv", this);
            mst_sqr = uvm_sequencer#(spi_mst_xfer)::type_id::create("mst_sqr", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            mst_drv.seq_item_port.connect(mst_sqr.seq_item_export);
        endfunction
    endclass
endpackage
