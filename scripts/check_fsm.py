"""Check state cells and exercise SEU recovery in Vivado's functional netlist.

Use the vendor UNISIM primitives. No behavioral RTL is linked in this test.
Each trial starts in the real idle state. For non-idle codes only the FSM Q
values are seeded, so these are checks of decoding, not protocol replay.
"""
from pathlib import Path
import argparse
import os
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build' / 'synth_reports'
NET = BUILD / 'serial_funcsim.v'
FSM = [
    ('uart_tx', 0, 'u_uart.u_core.u_tx', 6),
    ('uart_rx', 0, 'u_uart.u_core.u_rx', 6),
    ('spi_master_core_ext', 1, 'u_spi_master.u_core', 5),
    ('spi_slave_core_ext', 2, 'u_spi_slave.u_core', 2),
    ('i2c_master_core', 3, 'u_i2c_master.u_core', 12),
    ('i2c_slave_core', 4, 'u_i2c_slave.u_core', 7),
]
TB = """@timescale 1ns/1ps
module test;
  reg clk=0, rst_n=0, sel=0, ena=0, wr=0;
  reg [11:0] addr=0;
  reg [31:0] wd=0;
  wire [31:0] rd;
  wire ready, err;
  always #5 clk=~clk;
  serial_subsys_apb_top dut(
    .clk(clk), .rst_n(rst_n), .psel(sel), .penable(ena), .pwrite(wr),
    .paddr(addr), .pwdata(wd), .prdata(rd), .pready(ready), .pslverr(err),
    .uart_rxd(1'b1), .spi_m_miso(1'b0), .spi_s_cs_n(1'b1),
    .spi_s_sclk(1'b0), .spi_s_mosi(1'b0),
    .i2c_m_scl_i(1'b1), .i2c_m_sda_i(1'b1),
    .i2c_s_scl_i(1'b1), .i2c_s_sda_i(1'b1));
  task apb(input [11:0] a, input bit write_op, input [31:0] d);
    @(negedge clk);
    addr=a; sel=1; wr=write_op; wd=d;
    @(negedge clk); ena=1;
    @(posedge clk);
    if (ready!==1 || err!==0) $fatal(1,"APB %h",a);
    if (!write_op && rd[23]!==d[0]) $fatal(1,"STATUS[%h]=%h expected FSM_ERR=%b",a,rd,d[0]);
    @(negedge clk); sel=0; ena=0;
  endtask
  integer src, flip, vector;
  initial begin
    repeat(15) @(negedge clk); rst_n=1;
    repeat(10) @(negedge clk);
""".replace('@timescale',chr(96)+'timescale')


def bench():
    modules = dict(re.findall(r'^module (\w+)\s(.*?)^endmodule', NET.read_text(), re.M | re.S))
    tb = TB
    for mod, slot, path, width in FSM:
        body = modules[mod]
        cells = re.findall(r'^\s*(FD\w+) \\state_reg\[(\d+)\]\s', body, re.M)
        if sorted((int(i), c) for c, i in cells) != [(i, 'FDCE' if i else 'FDPE') for i in range(width)]:
            raise ValueError(f'{mod} state flops changed: {cells}')
        core = modules['uart_core' if slot == 0 else mod]
        if not re.search(r'FDCE \\err_status_reg\[7\]\s', core):
            raise ValueError(f'{mod} FSM_ERR storage missing')
        # Check the RTL codebook independently of the number of preserved cells.
        src = next((ROOT/'rtl').glob('*/'+mod.removesuffix('_ext')+'.v')).read_text()
        codes = [int(c, 2) for c in re.findall(r"ST_\w+\s*=\s*\d+'b([01]+);", src)]
        if sorted(codes) != [1 << i for i in range(width)]:
            raise ValueError(f'{mod} no longer uses the expected one-hot codebook')
        base = slot * 256
        pins = [f'dut.{path}.\\state_reg[{i}] .Q' for i in range(width)]
        state = '{'+','.join(reversed(pins))+'}'
        tb += f"""
    apb({base+4},1,1);
    apb({base+12},0,0);
    for(src=0;src<{width};src=src+1)
      for(flip=0;flip<{width};flip=flip+1) begin
        @(negedge clk);
        if ({state} !== {width}'d1) $fatal(1,"{mod} not idle");
        vector=1<<src;
"""
        for i,pin in enumerate(pins):
            if i == 0:
                tb += f"        if (src!=0) force {pin}=1'b0;\n"
            else:
                tb += f"        if (src=={i}) force {pin}=1'b1;\n"
        tb += f"""        #1;
        if ({state} !== vector[{width-1}:0]) $fatal(1,"{mod} seed");
        vector=vector ^ (1<<flip);
"""
        for i,pin in enumerate(pins):
            tb += f"        if (flip=={i}) begin if (src==flip) force {pin}=1'b0; else force {pin}=1'b1; end\n"
        tb += f"""        #1;
        if ({state} !== vector[{width-1}:0]) $fatal(1,"{mod} injection");
        @(posedge clk); #1;
"""
        for pin in pins:
            tb += f"        release {pin};\n"
        tb += f"""        #1;
        if ({state} !== {width}'d1) $fatal(1,"{mod} failed recovery src=%0d bit=%0d",src,flip);
        apb({base+12},0,1);
        apb({base+16},1,128);
        repeat(2) @(posedge clk);
        apb({base+12},0,0);
      end
    $display("PASS {mod} one-hot width={width} distance=2 flips={width*width} recovered, STATUS[23] set and cleared");
"""
    return tb + '    $display("PASS all FSM checks"); $finish;\n  end\nendmodule\n'


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--vivado', type=Path, default=os.getenv('XILINX_VIVADO', 'C:/Xilinx/Vivado/2022.2'))
    src = p.parse_args().vivado / 'data/verilog/src'
    (BUILD / 'test.sv').write_text(bench())
    subprocess.run(['iverilog', '-g2012', '-s', 'test', '-s', 'glbl', '-y', src/'unisims',
                    '-o', 'fault.vvp', 'test.sv', NET.name, src/'glbl.v'], cwd=BUILD, check=True)
    run = subprocess.run(['vvp', 'fault.vvp'], cwd=BUILD, text=True, stdout=subprocess.PIPE, timeout=180)
    print(run.stdout)
    run.check_returncode()
    if 'PASS all FSM checks' not in run.stdout:
        raise RuntimeError('Incomplete injection campaign')
    summary = 'Vivado funcsim / UNISIM / Icarus. Forced state outputs, other datapath registers idle.\n'
    summary += '\n'.join(line for line in run.stdout.splitlines() if line.startswith('PASS')) + '\n'
    (ROOT/'results/fsm_netlist.txt').write_text(summary)


if __name__ == '__main__':
    main()
