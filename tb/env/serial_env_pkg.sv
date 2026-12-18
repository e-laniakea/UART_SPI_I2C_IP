`timescale 1ns/1ps
// =============================================================================
// Package: serial_env_pkg
// Purpose: Unified UVM 1.2 Verification Environment integrating APB3 Agent,
//          RAL Model, independent UART/SPI/I2C VIP Agents, End-to-End
//          Analysis FIFOs/Checks, and Comprehensive Functional Coverage.
// =============================================================================
package serial_env_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"
    import apb_agent_pkg::*;
    import uart_agent_pkg::*;
    import spi_agent_pkg::*;
    import i2c_agent_pkg::*;
    import serial_ral_pkg::*;

    class serial_cov extends uvm_component;
        `uvm_component_utils(serial_cov)

        uvm_analysis_imp #(apb_seq_item, serial_cov) apb_imp;

        // Sampled APB fields
        logic [2:0] c_slot;
        logic [5:0] c_reg;
        bit         c_wr;
        bit         c_err;
        logic [4:0] c_irq;

        // Protocol-level functional coverage bins (sampled explicitly by tests)
        logic [1:0] u_bits;
        bit         u_par_en, u_par_odd, u_stop2, u_frac, u_loop;
        int         u_err_kind; // 0=ok, 1=par, 2=frm, 3=brk, 4=glitch, 5=idle_to

        bit         s_cpol, s_cpha, s_lsb, s_hold, s_loop;
        logic [2:0] s_cs;
        int         s_evt_kind; // 0=ok, 1=bad_cs, 2=m_to, 3=s_udf, 4=s_abort, 5=s_to

        int         i_speed;    // 0=100k, 1=400k, 2=1M
        int         i_op_kind;  // 0=wr, 1=rd, 2=restart, 3=stretch, 4=nack, 5=arb_tx, 6=arb_q2, 7=arb_rxack, 8=arb_stop, 9=bus_clr, 10=slv_rx_nack, 11=timeout

        covergroup cg_apb;
            cp_slot: coverpoint c_slot {
                bins uart  = {0};
                bins spim  = {1};
                bins spis  = {2};
                bins i2cm  = {3};
                bins i2cs  = {4};
                bins unmap = {5};
            }
            cp_wr:  coverpoint c_wr { bins rd = {0}; bins wr = {1}; }
            cp_err: coverpoint c_err { bins ok = {0}; bins slverr = {1}; }
            cp_irq: coverpoint c_irq {
                bins none    = {0};
                bins partial = {[1:30]};
                bins all_on  = {31};
            }
            cx_slot_rw: cross cp_slot, cp_wr;
        endgroup

        covergroup cg_uart;
            cp_bits: coverpoint u_bits { bins b5={0}; bins b6={1}; bins b7={2}; bins b8={3}; }
            cp_par:  coverpoint {u_par_en, u_par_odd} {
                bins none = {2'b00, 2'b01};
                bins even = {2'b10};
                bins odd  = {2'b11};
            }
            cp_stop: coverpoint u_stop2 { bins s1={0}; bins s2={1}; }
            cp_frac: coverpoint u_frac  { bins integer_div={0}; bins frac_div={1}; }
            cp_loop: coverpoint u_loop  { bins ext={0}; bins loop={1}; }
            cp_err:  coverpoint u_err_kind {
                bins ok={0}; bins par={1}; bins frm={2}; bins brk={3}; bins glitch={4}; bins to={5};
            }
            cx_fmt: cross cp_bits, cp_par, cp_stop;
        endgroup

        covergroup cg_spi;
            cp_mode: coverpoint {s_cpol, s_cpha} { bins m0={0}; bins m1={1}; bins m2={2}; bins m3={3}; }
            cp_lsb:  coverpoint s_lsb  { bins msb={0}; bins lsb={1}; }
            cp_hold: coverpoint s_hold { bins off={0}; bins on={1}; }
            cp_loop: coverpoint s_loop { bins ext={0}; bins loop={1}; }
            cp_cs:   coverpoint s_cs   { bins cs0={0}; bins cs1={1}; bins cs2={2}; bins cs3={3}; bins oob={[4:7]}; }
            cp_evt:  coverpoint s_evt_kind {
                bins ok={0}; bins bad_cs={1}; bins m_to={2}; bins s_udf={3}; bins s_abort={4}; bins s_to={5};
            }
            cx_mode_lsb: cross cp_mode, cp_lsb;
        endgroup

        covergroup cg_i2c;
            cp_spd: coverpoint i_speed { bins std100k={0}; bins fast400k={1}; bins fmp1m={2}; }
            cp_op:  coverpoint i_op_kind {
                bins wr={0}; bins rd={1}; bins restart={2}; bins stretch={3};
                bins nack={4}; bins arb_tx={5}; bins arb_q2={6}; bins arb_rxack={7};
                bins arb_stop={8}; bins bus_clr={9}; bins slv_rx_nack={10}; bins timeout={11};
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            apb_imp = new("apb_imp", this);
            cg_apb  = new();
            cg_uart = new();
            cg_spi  = new();
            cg_i2c  = new();
        endfunction

        function void write(apb_seq_item t);
            c_slot = (t.addr[11:8] <= 4'h4) ? t.addr[10:8] : 3'd5;
            c_reg  = t.addr[7:2];
            c_wr   = t.is_write;
            c_err  = t.slverr;
            c_irq  = t.irq_vec;
            cg_apb.sample();
        endfunction

        function void sample_uart(logic [1:0] b, bit pe, bit po, bit st2, bit fr, bit lp, int ek);
            u_bits = b; u_par_en = pe; u_par_odd = po; u_stop2 = st2;
            u_frac = fr; u_loop = lp; u_err_kind = ek;
            cg_uart.sample();
        endfunction

        function void sample_spi(bit cp, bit ch, bit lsb, bit hld, bit lp, logic [2:0] cs, int ek);
            s_cpol = cp; s_cpha = ch; s_lsb = lsb; s_hold = hld;
            s_loop = lp; s_cs = cs; s_evt_kind = ek;
            cg_spi.sample();
        endfunction

        function void sample_i2c(int spd, int op);
            i_speed = spd; i_op_kind = op;
            cg_i2c.sample();
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("COV_REPORT", $sformatf(
                "Functional Coverage: APB=%.1f%% UART=%.1f%% SPI=%.1f%% I2C=%.1f%%",
                cg_apb.get_inst_coverage(), cg_uart.get_inst_coverage(),
                cg_spi.get_inst_coverage(), cg_i2c.get_inst_coverage()), UVM_LOW)
        endfunction
    endclass

    class serial_env extends uvm_env;
        `uvm_component_utils(serial_env)

        apb_agent               apb_agt;
        uart_agent              uart_agt;
        spi_agent               spi_agt;
        i2c_agent               i2c_agt;

        serial_subsys_reg_block ral;
        apb_reg_adapter         ral_adapter;
        serial_cov              cov;

        // Analysis FIFOs for clean protocol-side checking in tests/scoreboards
        uvm_tlm_analysis_fifo #(uart_item)     uart_tx_fifo;
        uvm_tlm_analysis_fifo #(spi_word_item) spi_slv_fifo;
        uvm_tlm_analysis_fifo #(spi_word_item) spi_mst_fifo;
        uvm_tlm_analysis_fifo #(i2c_byte_item) i2c_slv_fifo;

        uart_cfg          u_cfg;
        spi_slave_bfm_cfg s_sbfm_cfg;
        i2c_slave_bfm_cfg i_sbfm_cfg;

        int spi_data_width = 8;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            void'(uvm_config_db#(int)::get(this, "", "spi_data_width", spi_data_width));

            u_cfg      = uart_cfg::type_id::create("u_cfg");
            s_sbfm_cfg = spi_slave_bfm_cfg::type_id::create("s_sbfm_cfg");
            i_sbfm_cfg = i2c_slave_bfm_cfg::type_id::create("i_sbfm_cfg");
            s_sbfm_cfg.data_width = spi_data_width;

            uvm_config_db#(uart_cfg)::set(this, "uart_agt*", "uart_cfg", u_cfg);
            uvm_config_db#(spi_slave_bfm_cfg)::set(this, "spi_agt*", "spi_sbfm_cfg", s_sbfm_cfg);
            uvm_config_db#(i2c_slave_bfm_cfg)::set(this, "i2c_agt*", "i2c_sbfm_cfg", i_sbfm_cfg);

            apb_agt  = apb_agent::type_id::create("apb_agt", this);
            uart_agt = uart_agent::type_id::create("uart_agt", this);
            spi_agt  = spi_agent::type_id::create("spi_agt", this);
            i2c_agt  = i2c_agent::type_id::create("i2c_agt", this);
            cov      = serial_cov::type_id::create("cov", this);

            uart_tx_fifo = new("uart_tx_fifo", this);
            spi_slv_fifo = new("spi_slv_fifo", this);
            spi_mst_fifo = new("spi_mst_fifo", this);
            i2c_slv_fifo = new("i2c_slv_fifo", this);

            ral = serial_subsys_reg_block::type_id::create("ral");
            ral.spi_data_width = spi_data_width;
            ral.build();
            ral_adapter = apb_reg_adapter::type_id::create("ral_adapter");
        endfunction

        function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            apb_agt.mon.ap.connect(cov.apb_imp);
            uart_agt.mon.tx_ap.connect(uart_tx_fifo.analysis_export);
            spi_agt.slv_bfm.ap.connect(spi_slv_fifo.analysis_export);
            spi_agt.mst_drv.ap.connect(spi_mst_fifo.analysis_export);
            i2c_agt.slv_bfm.ap.connect(i2c_slv_fifo.analysis_export);

            ral.default_map.set_sequencer(apb_agt.sqr, ral_adapter);
            ral.default_map.set_auto_predict(1);
        endfunction
    endclass
endpackage
