# 35T 独立回归 / Standalone board comparison

从本仓库根目录运行。`--help` 列出本工程实际支持的镜像。`--build` 在本地生成仿真参考和位流。`--check` 检查位流、RTL、约束、测试向量、目标器件、工具版本及建立和保持时间。两条命令均不访问硬件。

Run from the repository root. Use `--help` for the available image names. `--build` regenerates simulation references and implements one image. `--check` checks the bitstream, sources, constraints, reference data, part, tool version and setup/hold timing. Both commands work without hardware.

| IP | 首选示例 / Example | 其他镜像 / Further images |
| --- | --- | --- |
| UART / SPI / I²C | `uart` | `mix`, `rate` |
| FIFO | `fifo` | `fx1`, `fx2`, `fs0`–`fs3`, `ft0`–`ft3` |
| FFT / IFFT | `w24` | `w14`, `n128_w24_a1`, `n128_w15_a1`, `edge_w8`, `edge_iter8`, `edge_tw8`, `edge_f0` |

Windows PowerShell, Python 3.10+, Vivado 2022.2, ModelSim with UVM 1.2 (`vlib`, `vlog`, `vsim`, `vcover`), Icarus Verilog (`iverilog`, `vvp`) on PATH. The FFT build scripts expect `C:\Xilinx\Vivado\2022.2\bin\vivado.bat`. Python 包覆盖三类工程，按需安装。Install the packages needed for your tests. UART rate uses Matplotlib, FFT uses NumPy, FIFO banks use psutil and hardware access uses pyserial.

```powershell
python -m pip install pyserial numpy matplotlib psutil
python -B demo/standalone.py --help
python -B demo/standalone.py uart --build
python -B demo/standalone.py uart --check
```

## 上板与离线重放 / Hardware and replay

仅在 DaVinci Pro A7 35T 上执行 `--run`。接好一根 JTAG 和板载 CH340，选择 CH340 的实际串口。下载操作会替换 FPGA 当前的易失 SRAM 配置，完成后保留该镜像。无需连接 USB Slave。`--replay` 只检查本地最近一次同名镜像的记录和原始报文，要求保留相同的构建产物。日志在 `demo/rev4/runs/`。

Use `--run` on the DaVinci Pro A7 35T with one JTAG cable and the onboard CH340. Select its actual serial port. JTAG replaces the running SRAM configuration and leaves this test image loaded. USB Slave is unused. Keep the local build and `demo/rev4/runs/` for `--replay` to validate the latest matching run and packets offline.

```powershell
python -m serial.tools.list_ports -v
# Replace COM8 with the actual CH340 port.
python -B demo/standalone.py uart --run --port COM8
python -B demo/standalone.py uart --replay
```

串口为 115200 控制链路。串行套件的 `uart`、`mix`、`rate` 分别检查毛刺、双主机仲裁和波特率，刺激在 FPGA 内产生。FFT 的 `edge_*` 用于低精度边界表征，实板可与定点仿真完全一致，但仍未达到 4 LSB、95 dB 联合门限。

The UART control link runs at 115200 baud. The `uart`, `mix` and `rate` tests generate their own on-chip stimuli for glitches, multi-controller arbitration and baud-rate checks, respectively. FFT `edge_*` profiles characterize reduced precision. Exact fixed-point agreement can coexist with failure of the combined 4 LSB and 95 dB limits.
