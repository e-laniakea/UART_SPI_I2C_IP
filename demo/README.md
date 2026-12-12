# UART / SPI / I²C · DaVinci Pro A7-A 35T

[Open serial_demo.xpr](prj/serial_demo.xpr) · [中文说明](#中文说明) · [English](#english) · [Tcl](build.tcl)

## 中文说明

通过 USB 串口桥访问五个 APB 外设。板载 SPI Flash 和 I²C EEPROM 的测试只读。第二个 USB Slave 接口不能当 UART2 使用。

1. 完整克隆本仓库，在 Vivado 2022.2 打开 `demo/prj/serial_demo.xpr`。器件为 `xc7a35tfgg484-2`，顶层为 `serial_demo`。
2. 选择 **Generate Bitstream**，生成 `demo/prj/serial_demo.runs/impl_1/serial_demo.bit`。用 Hardware Manager 连接 JTAG，选择 **Program Device** 下载到易失配置存储器。
3. 用板载 CH340 打开 115200、8N1，关闭流控。十六进制发送下表请求，检查返回的标识。确认板卡型号和引脚与 [board.xdc](common/board.xdc) 一致。

[基础工程本次布局布线结果](measurements/base_timing.csv) · Vivado 2022.2 · WNS +2.573 ns · WHS +0.060 ns

## English

The UART bridge connects to five APB peripherals. Board Flash and EEPROM tests are read-only. The USB Slave connector does not provide a second UART.

1. Clone the entire repository and open `demo/prj/serial_demo.xpr` in Vivado 2022.2. Target `xc7a35tfgg484-2` with top `serial_demo`.
2. Select **Generate Bitstream**. In Hardware Manager, use **Program Device** to load `demo/prj/serial_demo.runs/impl_1/serial_demo.bit` over JTAG into volatile SRAM.
3. Check the board against [board.xdc](common/board.xdc). Open the onboard CH340 at 115200 baud, 8N1, no flow control. Send the hexadecimal request below and compare the ID.

| 读取 / Read | 请求 / Request (hex) | 预期响应 / Expected reply (hex) | ID |
|---|---|---|---|
| `0xFF00` | `A5 52 00 FF 00 00 00 00 98` | `5A 00 31 52 45 53 1C` | `0x53455231` |

### 从源码重建 / Rebuild from source

在 Vivado 命令行从仓库根目录执行。第一条 Vivado 命令在 `demo/vivado/` 创建工程，第二条完成综合、实现和时序检查，输出 `demo/serial_demo.bit` 及 `demo/reports/`。如需验证随仓库提供的 XPR，给第二条加 `-tclargs prj`。

From the repository root in a Vivado shell, the first Vivado command prepares `demo/vivado/`. The second builds `demo/serial_demo.bit` and writes timing and implementation reports to `demo/reports/`. Append `-tclargs prj` to build the included XPR instead.

```powershell
cd demo
vivado -mode batch -source build.tcl -tclargs create
vivado -mode batch -source build.tcl
```

### 在电脑上仿真 / Simulate locally

从仓库根目录运行，需 Python 3.10+ 和 Icarus Verilog，FFT 还需 NumPy。Run from the repository root with Python 3.10+ and Icarus Verilog on PATH. FFT also requires NumPy.

```powershell
python -B demo/sim/check.py
```

### 板级回归 / Board regression

9 个回归位流、5,828 条记录。包括 360 项 UART 短脉冲、100 项 I²C 异速仲裁和 2,728 项 SPI 检查。速率扫描由片内对端产生。 [验证说明](rev4/README_CN.md) · [总线检查](measurements/bus_comparison.csv)

Nine regression images produced 5,828 matching records, including 360 UART glitch cases, 100 mixed-rate I²C cases and 2,728 SPI checks. Baud sweeps use an on-chip peer. [Verification notes](rev4/README.md) · [Bus comparisons](measurements/bus_comparison.csv)

[分组 / Groups](measurements/groups.csv) · [逐项 / Details](measurements/comparison.csv) · [镜像 SHA-256 与时序 / Timing and hashes](measurements/images.csv)

[独立运行器 / Standalone runner](STANDALONE.md) 使用回归专用位流，和基础工程分开构建。保存原始串口日志和位流的目录由本地运行生成。The regression images have their own top modules. Run the following from the repository root to regenerate one reference and image without touching the board. Use the local runner instructions for explicit JTAG programming and packet replay.

```powershell
python -B demo/standalone.py uart --build
python -B demo/standalone.py uart --check
```
