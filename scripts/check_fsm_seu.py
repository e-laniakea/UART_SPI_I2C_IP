"""Verify preserved distance-2 one-hot FSM cells and run a 306-vector SEU campaign
directly on Vivado's synthesized UNISIM gate-level netlist (NO behavioral RTL linked).

  - Static Audit : Verifies all 6 FSM modules preserve exact FDPE/FDCE state_reg[0..W-1],
                   verifies 1-hot RTL codebooks, and verifies all 5 apb_reg_if modules
                   preserve FDCE evt_stat_reg[8] (FSM_ERR W1C).
  - Phase A (294): Exhaustive single-bit flip sweep (src=0..W-1, flip=0..W-1) across
                   all 6 FSMs (testing both en=0 on 0-hot and en=1 on 2-hot).
  - Phase B (12) : Live active-transfer SEU injections (0-hot & 2-hot per FSM during
                   active bus traffic), verifying 1-cycle recovery to ST_IDLE, safe
                   bus release, EVT_STAT[8] latch, irq_vec/irq_any propagation, and
                   immediate W1C clear.
"""
from pathlib import Path
import argparse
import os
import re
import subprocess

ROOT  = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build" / "vivado"
NET   = BUILD / "serial_safe_funcsim.v"

# (rtl_module, apb_slot, hierarchy_path_under_dut, one_hot_width)
FSM_SPECS = [
    ("uart_tx",         0, "u_uart.u_core.u_tx",   6),
    ("uart_rx",         0, "u_uart.u_core.u_rx",   6),
    ("spi_master_core", 1, "u_spi_master.u_core",  5),
    ("spi_slave_core",  2, "u_spi_slave.u_core",   2),
    ("i2c_master_core", 3, "u_i2c_master.u_core", 12),
    ("i2c_slave_core",  4, "u_i2c_slave.u_core",   7),
]


def find_rtl_file(mod_name: str) -> Path:
    matches = list((ROOT / "rtl").rglob(f"{mod_name}.v"))
    if len(matches) != 1:
        raise FileNotFoundError(f"Expected 1 RTL file for {mod_name}, found {matches}")
    return matches[0]


def verify_static_netlist(modules: dict[str, str]) -> None:
    for mod, _slot, _path, width in FSM_SPECS:
        key = mod if mod in modules else next(
            (k for k in modules if k.startswith(mod + "__")), None
        )
        if key is None:
            raise ValueError(f"Module {mod} missing from {NET.name}")
        body = modules[key]
        cells = re.findall(r"^\s*(FD\w+)\s+\\state_reg\[(\d+)\]\s", body, re.M)
        expected = [(i, "FDCE" if i else "FDPE") for i in range(width)]
        actual = sorted((int(idx), cell) for cell, idx in cells)
        if actual != expected:
            raise ValueError(
                f"{mod} state flip-flops mismatch: expected {expected}, got {actual}"
            )
        src = find_rtl_file(mod).read_text(encoding="utf-8")
        codes = [
            int(c.replace("_", ""), 2)
            for c in re.findall(r"ST_\w+\s*=\s*\d+'b([01_]+);", src)
        ]
        if sorted(codes) != [1 << i for i in range(width)]:
            raise ValueError(f"{mod} RTL codebook is not 1-hot width={width}: {codes}")

    reg_mods = [k for k in modules if k == "apb_reg_if" or k.startswith("apb_reg_if__")]
    if len(reg_mods) < 5:
        raise ValueError(f"Expected 5 apb_reg_if modules in netlist, found {len(reg_mods)}")
    for k in reg_mods:
        if not re.search(r"^\s*FDCE\b.*\\evt_stat_reg\[8\]\s", modules[k], re.M):
            raise ValueError(f"{k} missing preserved FDCE \\evt_stat_reg[8] for FSM_ERR")


def build_tb_sv() -> str:
    tb = """`timescale 1ns/1ps
module seu_test;
  reg clk = 1'b0;
  reg rst_n = 1'b0;
  reg sel = 1'b0;
  reg ena = 1'b0;
  reg wr  = 1'b0;
  reg [11:0] addr = 12'd0;
  reg [31:0] wd = 32'd0;
  wire [31:0] rd;
  wire ready, err;
  wire [4:0] irq_vec;
  wire irq_any;

  reg uart_rxd = 1'b1;
  wire uart_txd;

  wire spi_m_sclk, spi_m_mosi;
  reg spi_m_miso = 1'b0;
  wire [3:0] spi_m_cs_n;

  reg spi_s_cs_n = 1'b1;
  reg spi_s_sclk = 1'b0;
  reg spi_s_mosi = 1'b0;
  wire spi_s_miso_o, spi_s_miso_oe_n;

  wire i2c_m_scl_o, i2c_m_scl_oe_n, i2c_m_sda_o, i2c_m_sda_oe_n;
  reg  i2c_m_scl_drv = 1'b1, i2c_m_sda_drv = 1'b1;
  wire i2c_m_scl_i = i2c_m_scl_oe_n & i2c_m_scl_drv;
  wire i2c_m_sda_i = i2c_m_sda_oe_n & i2c_m_sda_drv;

  reg  i2c_s_scl_i = 1'b1, i2c_s_sda_i = 1'b1;
  wire i2c_s_scl_o, i2c_s_scl_oe_n, i2c_s_sda_o, i2c_s_sda_oe_n;

  always #5 clk = ~clk;

  serial_subsys_apb dut (
    .clk             (clk),
    .rst_n           (rst_n),
    .psel            (sel),
    .penable         (ena),
    .pwrite          (wr),
    .paddr           (addr),
    .pwdata          (wd),
    .prdata          (rd),
    .pready          (ready),
    .pslverr         (err),
    .irq_vec         (irq_vec),
    .irq_any         (irq_any),
    .uart_rxd        (uart_rxd),
    .uart_txd        (uart_txd),
    .spi_m_sclk      (spi_m_sclk),
    .spi_m_mosi      (spi_m_mosi),
    .spi_m_miso      (spi_m_miso),
    .spi_m_cs_n      (spi_m_cs_n),
    .spi_s_cs_n      (spi_s_cs_n),
    .spi_s_sclk      (spi_s_sclk),
    .spi_s_mosi      (spi_s_mosi),
    .spi_s_miso_o    (spi_s_miso_o),
    .spi_s_miso_oe_n (spi_s_miso_oe_n),
    .i2c_m_scl_i     (i2c_m_scl_i),
    .i2c_m_scl_o     (i2c_m_scl_o),
    .i2c_m_scl_oe_n  (i2c_m_scl_oe_n),
    .i2c_m_sda_i     (i2c_m_sda_i),
    .i2c_m_sda_o     (i2c_m_sda_o),
    .i2c_m_sda_oe_n  (i2c_m_sda_oe_n),
    .i2c_s_scl_i     (i2c_s_scl_i),
    .i2c_s_scl_o     (i2c_s_scl_o),
    .i2c_s_scl_oe_n  (i2c_s_scl_oe_n),
    .i2c_s_sda_i     (i2c_s_sda_i),
    .i2c_s_sda_o     (i2c_s_sda_o),
    .i2c_s_sda_oe_n  (i2c_s_sda_oe_n)
  );

  task automatic apb_wr(input [11:0] a, input [31:0] d);
    begin
      @(negedge clk);
      addr = a; sel = 1'b1; wr = 1'b1; wd = d; ena = 1'b0;
      @(negedge clk);
      ena = 1'b1;
      @(posedge clk);
      while (ready !== 1'b1) @(posedge clk);
      if (err !== 1'b0) begin
        $display("FAIL APB WR %03h pslverr=1", a);
        $finish;
      end
      @(negedge clk);
      sel = 1'b0; ena = 1'b0; wr = 1'b0;
    end
  endtask

  task automatic apb_rd_chk_fsm_err(input [11:0] a, input bit expect_err, input integer slot, input string tag);
    begin
      @(negedge clk);
      addr = a; sel = 1'b1; wr = 1'b0; ena = 1'b0;
      @(negedge clk);
      ena = 1'b1;
      @(posedge clk);
      while (ready !== 1'b1) @(posedge clk);
      if (err !== 1'b0) begin
        $display("FAIL APB RD %03h pslverr=1 (%s)", a, tag);
        $finish;
      end
      if (rd[8] !== expect_err) begin
        $display("FAIL %s EVT_STAT[%03h]=%08h expected bit[8]=%0b", tag, a, rd, expect_err);
        $finish;
      end
      if (irq_vec[slot] !== expect_err || irq_any !== expect_err) begin
        $display("FAIL %s irq_vec[%0d]=%b irq_any=%b expected %0b", tag, slot, irq_vec[slot], irq_any, expect_err);
        $finish;
      end
      @(negedge clk);
      sel = 1'b0; ena = 1'b0;
    end
  endtask

  task automatic check_bus_safe(input string tag);
    begin
      if (uart_txd !== 1'b1) begin $display("FAIL %s uart_txd=%b", tag, uart_txd); $finish; end
      if (spi_m_cs_n !== 4'hF) begin $display("FAIL %s spi_m_cs_n=%h", tag, spi_m_cs_n); $finish; end
      if (spi_s_miso_oe_n !== 1'b1) begin $display("FAIL %s spi_s_miso_oe_n=%b", tag, spi_s_miso_oe_n); $finish; end
      if (i2c_m_scl_oe_n !== 1'b1 || i2c_m_sda_oe_n !== 1'b1) begin
        $display("FAIL %s i2c_m oe_n=%b/%b", tag, i2c_m_scl_oe_n, i2c_m_sda_oe_n); $finish;
      end
      if (i2c_s_scl_oe_n !== 1'b1 || i2c_s_sda_oe_n !== 1'b1) begin
        $display("FAIL %s i2c_s oe_n=%b/%b", tag, i2c_s_scl_oe_n, i2c_s_sda_oe_n); $finish;
      end
    end
  endtask
"""

    state_exprs = {}
    pins_map = {}
    for mod, _slot, path, width in FSM_SPECS:
        pins = [f"dut.{path}.\\state_reg[{i}] .Q" for i in range(width)]
        pins_map[mod] = pins
        state_exprs[mod] = "{" + ", ".join(reversed(pins)) + "}"

        tb += f"""
  task live_inject_{mod}(input two_hot, input string tag);
    integer active_idx, flip_idx, i;
    reg [{width-1}:0] cur, target_vec;
    begin
      cur = {state_exprs[mod]};
      active_idx = -1;
      for (i = 0; i < {width}; i = i + 1) begin
        if (cur[i] === 1'b1) active_idx = i;
      end
      if (active_idx <= 0 || cur !== ({width}'d1 << active_idx)) begin
        $display("FAIL %s expected active non-idle 1-hot state, got %0b", tag, cur);
        $finish;
      end
      flip_idx = two_hot ? ((active_idx + 1) % {width}) : active_idx;
      target_vec = cur ^ ({width}'d1 << flip_idx);
      @(negedge clk);
"""
        for i, pin in enumerate(pins):
            tb += (
                f"      if (flip_idx == {i}) begin "
                f"if (two_hot) force {pin} = 1'b1; else force {pin} = 1'b0; end\n"
            )
        tb += f"""      #1;
      if ({state_exprs[mod]} !== target_vec) begin
        $display("FAIL %s force mismatch exp=%0b got=%0b", tag, target_vec, {state_exprs[mod]});
        $finish;
      end
      @(posedge clk); #1;
"""
        for pin in pins:
            tb += f"      release {pin};\n"
        tb += f"""      #1;
      if ({state_exprs[mod]} !== {width}'d1) begin
        $display("FAIL %s recovery state=%0b expected IDLE", tag, {state_exprs[mod]});
        $finish;
      end
    end
  endtask
"""

    tb += """
  integer src, flip, cyc;
  reg [11:0] vec12;

  initial begin
    repeat(15) @(negedge clk);
    rst_n = 1'b1;
    repeat(12) @(negedge clk);

    // Enable ONLY IRQ_EN[8] (FSM_ERR) across all 5 slots
    apb_wr(12'h014, 32'h0000_0100);
    apb_wr(12'h114, 32'h0000_0100);
    apb_wr(12'h214, 32'h0000_0100);
    apb_wr(12'h314, 32'h0000_0100);
    apb_wr(12'h414, 32'h0000_0100);

    // Configure compact dividers for fast Phase B live transfers
    apb_wr(12'h008, 32'h0003_0004); // UART 8N1, div=4
    apb_wr(12'h108, 32'h0000_0004); // SPI_M div=4
    apb_wr(12'h308, 32'h0010_0010); // I2C_M 16/16
    apb_wr(12'h408, 32'h0000_0250); // I2C_S own_addr=0x50, tsu_dat=2
    repeat(5) @(posedge clk);
"""

    # Phase A: 294 exhaustive single-bit SEU vectors (en=0 on 0-hot, en=1 on 2-hot)
    for mod, slot, _path, width in FSM_SPECS:
        base = slot * 256
        pins = pins_map[mod]
        st = state_exprs[mod]
        tb += f"""
    // ---- Phase A: {mod} ({width}x{width} = {width*width} vectors) ----
    apb_wr(12'h{base+0x10:03x}, 32'h0000_01FF);
    apb_rd_chk_fsm_err(12'h{base+0x10:03x}, 1'b0, {slot}, "{mod}_pre");
    for (src = 0; src < {width}; src = src + 1) begin
      for (flip = 0; flip < {width}; flip = flip + 1) begin
        // Verify SEU detection works BOTH when en=0 (0-hot) and en=1 (2-hot)
        apb_wr(12'h{base+0x04:03x}, (src == flip) ? 32'h0000_0000 : 32'h0000_0001);
        @(negedge clk);
        if ({st} !== {width}'d1) begin
          $display("FAIL {mod} not in IDLE before src=%0d flip=%0d got=%0b", src, flip, {st});
          $finish;
        end
        vec12 = 12'd1 << src;
"""
        for i, pin in enumerate(pins):
            if i == 0:
                tb += f"        if (src != 0) force {pin} = 1'b0;\n"
            else:
                tb += f"        if (src == {i}) force {pin} = 1'b1;\n"
        tb += f"""        #1;
        if ({st} !== vec12[{width-1}:0]) begin
          $display("FAIL {mod} seed src=%0d got=%0b", src, {st});
          $finish;
        end
        vec12 = vec12 ^ (12'd1 << flip);
"""
        for i, pin in enumerate(pins):
            tb += f"        if (flip == {i}) begin if (src == flip) force {pin} = 1'b0; else force {pin} = 1'b1; end\n"
        tb += f"""        #1;
        if ({st} !== vec12[{width-1}:0]) begin
          $display("FAIL {mod} inject src=%0d flip=%0d got=%0b", src, flip, {st});
          $finish;
        end
        @(posedge clk); #1;
"""
        for pin in pins:
            tb += f"        release {pin};\n"
        tb += f"""        #1;
        if ({st} !== {width}'d1) begin
          $display("FAIL {mod} recovery src=%0d flip=%0d state=%0b", src, flip, {st});
          $finish;
        end
        check_bus_safe("{mod}_phaseA");
        @(posedge clk);
        apb_rd_chk_fsm_err(12'h{base+0x10:03x}, 1'b1, {slot}, "{mod}_phaseA_set");
        apb_wr(12'h{base+0x10:03x}, 32'h0000_0100);
        @(posedge clk);
        apb_rd_chk_fsm_err(12'h{base+0x10:03x}, 1'b0, {slot}, "{mod}_phaseA_clr");
      end
    end
    $display("PASS PhaseA {mod} width={width} distance=2 vectors={width*width} recovered, bus_safe=1, EVT_STAT[8]+IRQ W1C ok");
"""

    # Phase B: 12 live active-transfer SEU injections
    tb += """
    // Enable all 5 peripherals for Phase B live active-transfer injections
    apb_wr(12'h004, 32'h0000_0001);
    apb_wr(12'h104, 32'h0000_0001);
    apb_wr(12'h204, 32'h0000_0001);
    apb_wr(12'h304, 32'h0000_0011);
    apb_wr(12'h404, 32'h0000_0011);

    // 1. UART TX (0-hot & 2-hot while transmitting)
    apb_wr(12'h020, 32'h0000_00A5);
    cyc = 0; while (""" + state_exprs["uart_tx"] + """ === 6'd1 && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_uart_tx(1'b0, "uart_tx_live_0hot");
    check_bus_safe("uart_tx_live_0hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h010, 1'b1, 0, "uart_tx_live_0hot");
    apb_wr(12'h010, 32'h0000_0100);

    apb_wr(12'h020, 32'h0000_003C);
    cyc = 0; while (""" + state_exprs["uart_tx"] + """ === 6'd1 && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_uart_tx(1'b1, "uart_tx_live_2hot");
    check_bus_safe("uart_tx_live_2hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h010, 1'b1, 0, "uart_tx_live_2hot");
    apb_wr(12'h010, 32'h0000_0100);

    // 2. UART RX (0-hot & 2-hot during active reception)
    @(negedge clk); uart_rxd = 1'b0;
    cyc = 0; while (""" + state_exprs["uart_rx"] + """ === 6'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    @(negedge clk); uart_rxd = 1'b1;
    live_inject_uart_rx(1'b0, "uart_rx_live_0hot");
    check_bus_safe("uart_rx_live_0hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h010, 1'b1, 0, "uart_rx_live_0hot");
    apb_wr(12'h010, 32'h0000_0100);

    @(negedge clk); uart_rxd = 1'b0;
    cyc = 0; while (""" + state_exprs["uart_rx"] + """ === 6'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    @(negedge clk); uart_rxd = 1'b1;
    live_inject_uart_rx(1'b1, "uart_rx_live_2hot");
    check_bus_safe("uart_rx_live_2hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h010, 1'b1, 0, "uart_rx_live_2hot");
    apb_wr(12'h010, 32'h0000_0100);

    // 3. SPI Master (0-hot & 2-hot during CS low & shift)
    apb_wr(12'h120, 32'h0000_0055);
    cyc = 0; while (""" + state_exprs["spi_master_core"] + """ === 5'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_spi_master_core(1'b0, "spi_master_live_0hot");
    check_bus_safe("spi_master_live_0hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h110, 1'b1, 1, "spi_master_live_0hot");
    apb_wr(12'h110, 32'h0000_0100);

    apb_wr(12'h120, 32'h0000_00AA);
    cyc = 0; while (""" + state_exprs["spi_master_core"] + """ === 5'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_spi_master_core(1'b1, "spi_master_live_2hot");
    check_bus_safe("spi_master_live_2hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h110, 1'b1, 1, "spi_master_live_2hot");
    apb_wr(12'h110, 32'h0000_0100);

    // 4. SPI Slave (0-hot & 2-hot while selected — MISO must release Hi-Z even while CS stays low!)
    @(negedge clk); spi_s_cs_n = 1'b0;
    cyc = 0; while (""" + state_exprs["spi_slave_core"] + """ === 2'd1 && cyc < 50) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_spi_slave_core(1'b0, "spi_slave_live_0hot");
    check_bus_safe("spi_slave_live_0hot");
    @(negedge clk); spi_s_cs_n = 1'b1;
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h210, 1'b1, 2, "spi_slave_live_0hot");
    apb_wr(12'h210, 32'h0000_0100);
    repeat(6) @(posedge clk);

    @(negedge clk); spi_s_cs_n = 1'b0;
    cyc = 0; while (""" + state_exprs["spi_slave_core"] + """ === 2'd1 && cyc < 50) begin @(posedge clk); cyc = cyc + 1; end
    live_inject_spi_slave_core(1'b1, "spi_slave_live_2hot");
    check_bus_safe("spi_slave_live_2hot");
    @(negedge clk); spi_s_cs_n = 1'b1;
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h210, 1'b1, 2, "spi_slave_live_2hot");
    apb_wr(12'h210, 32'h0000_0100);
    repeat(6) @(posedge clk);

    // 5. I2C Master (0-hot & 2-hot during START/TX)
    apb_wr(12'h320, 32'h0000_05A0); // START + WRITE + 0xA0
    cyc = 0; while (""" + state_exprs["i2c_master_core"] + """ === 12'd1 && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
    repeat(20) @(posedge clk);
    live_inject_i2c_master_core(1'b0, "i2c_master_live_0hot");
    check_bus_safe("i2c_master_live_0hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h310, 1'b1, 3, "i2c_master_live_0hot");
    apb_wr(12'h310, 32'h0000_0100);
    // Clean external STOP pulse so bus_busy_r=0 before 2nd injection
    @(negedge clk); i2c_m_sda_drv = 1'b0; repeat(10) @(posedge clk);
    @(negedge clk); i2c_m_sda_drv = 1'b1; repeat(10) @(posedge clk);

    apb_wr(12'h320, 32'h0000_0555);
    cyc = 0; while (""" + state_exprs["i2c_master_core"] + """ === 12'd1 && cyc < 200) begin @(posedge clk); cyc = cyc + 1; end
    repeat(20) @(posedge clk);
    live_inject_i2c_master_core(1'b1, "i2c_master_live_2hot");
    check_bus_safe("i2c_master_live_2hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h310, 1'b1, 3, "i2c_master_live_2hot");
    apb_wr(12'h310, 32'h0000_0100);

    // 6. I2C Slave (0-hot & 2-hot after START enters ST_ADDR)
    @(negedge clk); i2c_s_sda_i = 1'b0;
    cyc = 0; while (""" + state_exprs["i2c_slave_core"] + """ === 7'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    @(negedge clk); i2c_s_scl_i = 1'b0;
    repeat(10) @(posedge clk);
    live_inject_i2c_slave_core(1'b0, "i2c_slave_live_0hot");
    check_bus_safe("i2c_slave_live_0hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h410, 1'b1, 4, "i2c_slave_live_0hot");
    apb_wr(12'h410, 32'h0000_0100);
    @(negedge clk); i2c_s_scl_i = 1'b1; repeat(10) @(posedge clk);
    @(negedge clk); i2c_s_sda_i = 1'b1; repeat(10) @(posedge clk);

    @(negedge clk); i2c_s_sda_i = 1'b0;
    cyc = 0; while (""" + state_exprs["i2c_slave_core"] + """ === 7'd1 && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
    @(negedge clk); i2c_s_scl_i = 1'b0;
    repeat(10) @(posedge clk);
    live_inject_i2c_slave_core(1'b1, "i2c_slave_live_2hot");
    check_bus_safe("i2c_slave_live_2hot");
    @(posedge clk);
    apb_rd_chk_fsm_err(12'h410, 1'b1, 4, "i2c_slave_live_2hot");
    apb_wr(12'h410, 32'h0000_0100);

    $display("PASS PhaseB live_active_injections=12/12 recovered, bus_safe=1, EVT_STAT[8]+IRQ W1C ok");
    $display("PASS all 306 SEU checks (294 exhaustive codebook + 12 live active)");
    $finish;
  end
endmodule
"""
    return tb


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--vivado", type=Path, default=Path(os.getenv("XILINX_VIVADO", "C:/Xilinx/Vivado/2022.2")))
    p.add_argument("--iverilog", type=str, default="C:/iverilog/bin/iverilog.exe")
    p.add_argument("--vvp", type=str, default="C:/iverilog/bin/vvp.exe")
    args = p.parse_args()

    if not NET.exists():
        raise FileNotFoundError(f"Synthesized netlist not found: {NET}")

    net_text = NET.read_text(encoding="utf-8", errors="replace")
    modules = dict(re.findall(r"^module (\S+)\s(.*?)^endmodule", net_text, re.M | re.S))
    verify_static_netlist(modules)

    tb_path = BUILD / "seu_test.sv"
    tb_path.write_text(build_tb_sv(), encoding="utf-8")

    src = args.vivado / "data" / "verilog" / "src"
    subprocess.run(
        [
            args.iverilog, "-g2012",
            "-s", "seu_test", "-s", "glbl",
            "-y", str(src / "unisims"),
            "-o", "seu_fault.vvp",
            "seu_test.sv", NET.name, str(src / "glbl.v"),
        ],
        cwd=BUILD,
        check=True,
    )
    run = subprocess.run(
        [args.vvp, "seu_fault.vvp"],
        cwd=BUILD,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        timeout=180,
    )
    print(run.stdout)
    run.check_returncode()
    if "PASS all 306 SEU checks" not in run.stdout:
        raise RuntimeError("Incomplete or failed SEU fault-injection campaign")

    summary_lines = [
        "Vivado 2022.2 SERIAL_SAFE_FSM funcsim + UNISIM primitives + Icarus Verilog SEU Campaign",
        "Static Audit: ALL 6 FSM modules preserve exact FDPE/FDCE state_reg[0..W-1], 1-hot RTL codebooks verified, all 5 apb_reg_if modules preserve FDCE evt_stat_reg[8].",
    ]
    summary_lines.extend(
        line for line in run.stdout.splitlines() if line.startswith("PASS")
    )
    out_rpt = ROOT / "results" / "seu_netlist_report.txt"
    out_rpt.write_text("\n".join(summary_lines) + "\n", encoding="utf-8")
    print(f"=== SEU Gate-Level Report Saved to {out_rpt} ===")


if __name__ == "__main__":
    main()
