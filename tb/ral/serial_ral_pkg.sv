`timescale 1ns/1ps
// =============================================================================
// Package: serial_ral_pkg
// Purpose: UVM Register Abstraction Layer (RAL) covering all 5 peripheral
//          slots with exact RO/RW/WO/W1C field access policies and reset values.
// =============================================================================
package serial_ral_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    // Generic 32-bit masked register helper
    class masked_ro_reg extends uvm_reg;
        `uvm_object_utils(masked_ro_reg)
        uvm_reg_field val;
        uvm_reg_data_t rst_v;

        function new(string name = "masked_ro_reg", uvm_reg_data_t rst_val = 0);
            super.new(name, 32, UVM_NO_COVERAGE);
            rst_v = rst_val;
        endfunction

        virtual function void build();
            val = uvm_reg_field::type_id::create("val");
            val.configure(this, 32, 0, "RO", 1, rst_v, 1, 0, 1);
        endfunction
    endclass

    class masked_rw_reg extends uvm_reg;
        `uvm_object_utils(masked_rw_reg)
        uvm_reg_field bits[32];
        uvm_reg_data_t mask_v;
        uvm_reg_data_t rst_v;

        function new(string name = "masked_rw_reg",
                     uvm_reg_data_t mask_val = 32'hFFFF_FFFF,
                     uvm_reg_data_t rst_val  = 32'h0000_0000);
            super.new(name, 32, UVM_NO_COVERAGE);
            mask_v = mask_val;
            rst_v  = rst_val;
        endfunction

        virtual function void build();
            for (int i = 0; i < 32; i++) begin
                bits[i] = uvm_reg_field::type_id::create($sformatf("b%0d", i));
                if (mask_v[i])
                    bits[i].configure(this, 1, i, "RW", 0, rst_v[i], 1, 1, 0);
                else
                    bits[i].configure(this, 1, i, "RO", 0, 1'b0, 1, 0, 0);
            end
        endfunction
    endclass

    class w1c_evt_reg extends uvm_reg;
        `uvm_object_utils(w1c_evt_reg)
        uvm_reg_field evt;
        uvm_reg_field rsvd;

        function new(string name = "w1c_evt_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            evt  = uvm_reg_field::type_id::create("evt");
            rsvd = uvm_reg_field::type_id::create("rsvd");
            evt.configure (this, 9,  0, "W1C", 1, 9'h000, 1, 1, 0);
            rsvd.configure(this, 23, 9, "RO",  0, 23'd0,  1, 0, 0);
        endfunction
    endclass

    class wo_data_reg extends uvm_reg;
        `uvm_object_utils(wo_data_reg)
        uvm_reg_field data;

        function new(string name = "wo_data_reg");
            super.new(name, 32, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            data = uvm_reg_field::type_id::create("data");
            data.configure(this, 32, 0, "WO", 0, 32'd0, 1, 1, 1);
        endfunction
    endclass

    class periph_reg_block extends uvm_reg_block;
        `uvm_object_utils(periph_reg_block)

        masked_ro_reg IP_ID;
        masked_rw_reg CTRL;
        masked_rw_reg CFG;
        masked_ro_reg STATUS;
        w1c_evt_reg   EVT_STAT;
        masked_rw_reg IRQ_EN;
        masked_ro_reg IRQ_STAT;
        masked_ro_reg FIFO_LVL;
        wo_data_reg   TX_DATA;
        masked_ro_reg RX_DATA;
        masked_rw_reg TIMEOUT;
        masked_rw_reg CFG2;

        uvm_reg_data_t p_id, p_ctrl_mask, p_ctrl_rst, p_cfg_mask, p_cfg_rst, p_cfg2_mask, p_cfg2_rst;

        function new(string name = "periph_reg_block");
            super.new(name, UVM_NO_COVERAGE);
        endfunction

        function void set_params(
            uvm_reg_data_t id,
            uvm_reg_data_t ctrl_mask, uvm_reg_data_t ctrl_rst,
            uvm_reg_data_t cfg_mask,  uvm_reg_data_t cfg_rst,
            uvm_reg_data_t cfg2_mask, uvm_reg_data_t cfg2_rst
        );
            p_id        = id;
            p_ctrl_mask = ctrl_mask;
            p_ctrl_rst  = ctrl_rst;
            p_cfg_mask  = cfg_mask;
            p_cfg_rst   = cfg_rst;
            p_cfg2_mask = cfg2_mask;
            p_cfg2_rst  = cfg2_rst;
        endfunction

        virtual function void build();
            default_map = create_map("default_map", 'h0, 4, UVM_LITTLE_ENDIAN);

            IP_ID    = new("IP_ID", p_id);
            CTRL     = new("CTRL", p_ctrl_mask, p_ctrl_rst);
            CFG      = new("CFG", p_cfg_mask, p_cfg_rst);
            STATUS   = new("STATUS", 32'h0000_0154); // rx_ae=1, tx_ae=1, rx_empty=1, tx_empty=1
            EVT_STAT = new("EVT_STAT");
            IRQ_EN   = new("IRQ_EN", 32'h0000_01FF, 32'h0000_0000);
            IRQ_STAT = new("IRQ_STAT", 32'h0003_0000); // raw[1:0] = tx_ae|tx_empty
            FIFO_LVL = new("FIFO_LVL", 32'h0000_0000);
            TX_DATA  = new("TX_DATA");
            RX_DATA  = new("RX_DATA", 32'h0000_0000);
            TIMEOUT  = new("TIMEOUT", 32'hFFFF_FFFF, 32'h0000_0000);
            CFG2     = new("CFG2", p_cfg2_mask, p_cfg2_rst);

            IP_ID.configure(this);    IP_ID.build();
            CTRL.configure(this);     CTRL.build();
            CFG.configure(this);      CFG.build();
            STATUS.configure(this);   STATUS.build();
            EVT_STAT.configure(this); EVT_STAT.build();
            IRQ_EN.configure(this);   IRQ_EN.build();
            IRQ_STAT.configure(this); IRQ_STAT.build();
            FIFO_LVL.configure(this); FIFO_LVL.build();
            TX_DATA.configure(this);  TX_DATA.build();
            RX_DATA.configure(this);  RX_DATA.build();
            TIMEOUT.configure(this);  TIMEOUT.build();
            CFG2.configure(this);     CFG2.build();

            // Exclude side-effect / live-volatile registers from blind bit-bash
            uvm_resource_db#(bit)::set({"REG::", RX_DATA.get_full_name()},  "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", TX_DATA.get_full_name()},  "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", CTRL.get_full_name()},     "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", EVT_STAT.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", STATUS.get_full_name()},   "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", IRQ_STAT.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", FIFO_LVL.get_full_name()}, "NO_REG_BIT_BASH_TEST", 1, this);
            uvm_resource_db#(bit)::set({"REG::", RX_DATA.get_full_name()},  "NO_REG_HW_RESET_TEST", 1, this);

            default_map.add_reg(IP_ID,    'h00, "RO");
            default_map.add_reg(CTRL,     'h04, "RW");
            default_map.add_reg(CFG,      'h08, "RW");
            default_map.add_reg(STATUS,   'h0C, "RO");
            default_map.add_reg(EVT_STAT, 'h10, "RW");
            default_map.add_reg(IRQ_EN,   'h14, "RW");
            default_map.add_reg(IRQ_STAT, 'h18, "RO");
            default_map.add_reg(FIFO_LVL, 'h1C, "RO");
            default_map.add_reg(TX_DATA,  'h20, "WO");
            default_map.add_reg(RX_DATA,  'h24, "RO");
            default_map.add_reg(TIMEOUT,  'h28, "RW");
            default_map.add_reg(CFG2,     'h2C, "RW");
        endfunction
    endclass

    class serial_subsys_reg_block extends uvm_reg_block;
        `uvm_object_utils(serial_subsys_reg_block)

        periph_reg_block uart;
        periph_reg_block spi_m;
        periph_reg_block spi_s;
        periph_reg_block i2c_m;
        periph_reg_block i2c_s;

        int spi_data_width = 8;

        function new(string name = "serial_subsys_reg_block");
            super.new(name, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            uvm_reg_data_t fill_mask = (spi_data_width == 32) ? 32'hFFFF_FFFF :
                                       ((32'd1 << spi_data_width) - 32'd1);

            default_map = create_map("subsys_map", 'h0, 4, UVM_LITTLE_ENDIAN);

            uart  = periph_reg_block::type_id::create("uart");
            spi_m = periph_reg_block::type_id::create("spi_m");
            spi_s = periph_reg_block::type_id::create("spi_s");
            i2c_m = periph_reg_block::type_id::create("i2c_m");
            i2c_s = periph_reg_block::type_id::create("i2c_s");

            uart.set_params (32'h5541_0200, 32'h09, 32'h00, 32'hFF1F_FFFF, 32'h0003_001A, 32'h0, 32'h0);
            spi_m.set_params(32'h5350_0200, 32'h19, 32'h00, 32'h003F_FFFF, 32'h0000_0004, 32'h0, 32'h0);
            spi_s.set_params(32'h5353_0200, 32'h01, 32'h00, 32'h0000_0007, 32'h0000_0000, fill_mask, fill_mask);
            i2c_m.set_params(32'h4932_0200, 32'h11, 32'h10, 32'hFFFF_FFFF, 32'h00FA_00FA, 32'h0, 32'h0);
            i2c_s.set_params(32'h4953_0200, 32'h11, 32'h10, 32'h0000_FF7F, 32'h0000_1A50, 32'h0, 32'h0);

            uart.configure(this);  uart.build();
            spi_m.configure(this); spi_m.build();
            spi_s.configure(this); spi_s.build();
            i2c_m.configure(this); i2c_m.build();
            i2c_s.configure(this); i2c_s.build();

            default_map.add_submap(uart.default_map,  'h000);
            default_map.add_submap(spi_m.default_map, 'h100);
            default_map.add_submap(spi_s.default_map, 'h200);
            default_map.add_submap(i2c_m.default_map, 'h300);
            default_map.add_submap(i2c_s.default_map, 'h400);

            lock_model();
        endfunction
    endclass
endpackage
