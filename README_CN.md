# UART_SPI_I2C_IP

[English](README.md) | [中文文档](README_CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#目录结构)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#仿真验证与覆盖率)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20162--269%20MHz-EA580C.svg)](#artix-7-综合结果)

纯 Verilog-2001 编写的 **UART、SPI 主从机、I2C 主从机** 外设 IP 库，统一挂载 AMBA APB3 总线，包含故障注入单元测试、UVM 1.2 子系统验证、覆盖率统计和 Artix-7 综合数据。

## 包含的 IP 核与实测数据

| IP 核 | 接口 | 核心功能 | Artix-7 LUTs / FFs | 估算主频 | 语句 / 分支 / 状态机状态覆盖率 |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16 倍过采样 3 样本表决、5-8 位、校验/停止位、BIT 环回、错误计数、超时 | 414 / 280 | 247.40 MHz | 94.8% / 93.6% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI 主机 | 4 种 `(CPOL,CPHA)` 模式、8/16/32 位、MSB/LSB、1-8 片选、`cs_hold`、BIT | 290 / 217 | 210.39 MHz | 95.2% / 89.2% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI 从机 | 全 `clk` 同步、4 模式、三态 MISO、TX 下溢与片选中止检测 | 245 / 179 | 269.18 MHz | 92.9% / 89.2% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + 开漏 | Std/Fast/Fm+、命令 FIFO、ReSTART 读、时钟延展等待、`arb_lost`、`bus_timeout` | 582 / 274 | 161.52 MHz | 88.1% / 87.8% / 100.0% |
| **`i2c_slave_apb_top`** | APB3 + 开漏 | 7 位可配地址、3 拍去毛刺、START/ReSTART/STOP、SCL 延展、超时恢复 | 338 / 205 | 205.38 MHz | 84.7% / 85.4% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b 地址) | 集成全部 5 核（`0x000..0x4FF`）+ 错址 `pslverr` + `irq_vec[4:0]` | 1881 / 1155 | 161.52 MHz | 91.2% / 89.8% / 100.0%（整库） |

6 个顶层在 Artix-7（`xc7a35tcpg236-1`）上全部为 **0 BRAM、0 Latch**。

## 主要特性

- **单时钟域同步**：无门控或分频派生时钟；SPI/I2C 从机全同步于 `clk`，UART 波特率用单周期 `tick_16x` 脉冲驱动
- **复位与引脚同步**：所有 `*_apb_top` 内置 `do254_rst_sync` 复位同步桥和 `rst_busy` 总线保护，外部输入经 `do254_sync_ff`（`ASYNC_REG`）打拍
- **数字滤波**：I2C 引脚经过 3 拍一致性去毛刺（`do254_glitch_filter`），UART `rxd` 采用 16 倍过采样 3 样本表决
- **安全状态机**：保留冗余未用编码，`default` 分支自动复归空闲并锁存 `fsm_err`（`STATUS[23]`）
- **分离式开漏与环回**：内部不使用 `inout`（拆分为 `*_i`/`*_o`/`*_oe_n`），UART 与 SPI 主机支持片内 BIT 环回（`CTRL[3]`）

三层架构与寄存器细节见 [`docs/do254/HDD_ARCHITECTURE_CN.md`](docs/do254/HDD_ARCHITECTURE_CN.md)。

## APB3 地址与寄存器

在 `serial_subsys_apb_top`（`paddr[11:0]`）中地址分配为：`0x000` UART、`0x100` SPI Master、`0x200` SPI Slave、`0x300` I2C Master、`0x400` I2C Slave（`0x500..0xFFF` 返回 `pslverr = 1`）。

| 偏移 | 寄存器 | 权限 | 说明 |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | 核识别码（`0x55410100` / `0x53500100` / `0x53530100` / `0x49320100` / `0x49530100`） |
| `0x04` | `CTRL` | RW | `[0]` 使能、`[1]` TX 清空、`[2]` RX 清空、`[3]` 环回、`[4]` 清错计数、`[5]` 模式开关 |
| `0x08` | `CFG` | RW | 波特率/分频/预分频以及位宽、极性、从机地址配置 |
| `0x0C` | `STATUS` | RO | `[1:0]` 忙标志、`[9:2]` FIFO 状态、`[23:16]` 粘性错误（`[23]` = `fsm_err`） |
| `0x10` | `ERR_CLR` | W1C | 写 1 清除 `STATUS[23:16]` 对应错误位（I2C 主机 `bit 3` 保留） |
| `0x14` | `IRQ_EN` | RW | 中断屏蔽（`[7]` 错误、`[6]` 空闲/超时、`[5:0]` FIFO 水位） |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` 原始中断、`[7:0]` 屏蔽后中断 |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | 写入发送数据（I2C 主机含 `{cmd[12:8], data[7:0]}`） |
| `0x24` | `RX_DATA` | RO | 读取接收数据 |
| `0x28` | `ERR_CNT` | RO | 16 位饱和错误计数器 |
| `0x2C` | `TIMEOUT` | RW | 32 位看门狗超时周期阈值 |

## 目录结构

```text
UART_SPI_I2C_IP/
├── rtl/
│   ├── common/                  # do254_sync_ff、do254_rst_sync、do254_glitch_filter、do254_sync_fifo
│   ├── uart/                    # uart_baud_gen、uart_tx、uart_rx、uart_core、uart_apb_top
│   ├── spi/                     # spi_master_{core,apb_top}、spi_slave_{core,apb_top}
│   ├── i2c/                     # i2c_master_{core,apb_top}、i2c_slave_{core,apb_top}
│   └── serial_subsys_apb_top.v  # 5 核集成 APB3 子系统顶层
├── constraints/                 # serial_ip_timing.xdc
├── tb/
│   ├── common/apb_bfm.sv        # APB3 主机 BFM 与协议断言
│   ├── unit/                    # tb_uart、tb_spi、tb_i2c（功能 + 故障注入 + SEU 注入）
│   └── uvm/                     # UVM 1.2 验证环境、计分板、覆盖率与子系统测试
├── bench/                       # Vivado OOC 综合脚本与报告解析/绘图脚本
├── scripts/                     # run_sim.ps1、run_synth.ps1、check_cleanroom.ps1
├── results/                     # coverage_summary.txt、hardware_metrics.csv
└── docs/
    ├── do254/                   # HRD、HDD (中/英)、HVP、HRVM、CODING_STANDARD
    └── images/                  # artix7_resources_fmax.png
```

## 仿真验证与覆盖率

在 ModelSim SE-64 10.5 下通过 `.\scripts\run_sim.ps1` 运行：
- **`tb_uart`（PASS）**：`5-8` 位、奇偶/无校验、`1/2` 停止位、BIT 环回、16 字节突发、`+/-2.08%` 频偏连续接收、精确发包周期、毛刺抑制、错误注入及 SEU 状态恢复。
- **`tb_spi`（PASS）**：4 种 `(CPOL, CPHA)`、MSB/LSB、多片选、`cs_hold` 连发、`sclk_div=1` BIT 验证、从机下溢、片选提前中止与主从 SEU 恢复。
- **`tb_i2c`（PASS）**：Std/Fast/Fm+、多字节读写、Repeated-START 读、时钟延展、全 16 位分频 STOP、NACK/`arb_lost` 队列清理、SCL 超时恢复及主从 SEU 恢复。
- **`serial_uvm_tb`（PASS）**：UVM 1.2 APB Agent + 计分板并发校验 24 笔多外设传输，APB 槽位与读写覆盖率 **100.00%**。
- **`vcover` 合并代码覆盖率（[results/coverage_summary.txt](results/coverage_summary.txt)）**：语句 **91.2%**（`1061/1163`）、分支 **89.8%**（`585/651`）、FSM 状态 **100.0%**（`42/42`）、FSM 跳转 **73.6%**（`67/91`）。

## Artix-7 综合结果

Vivado 2022.2 面向 `xc7a35tcpg236-1`、`100 MHz`（`10.0 ns`）约束的 Out-of-Context 综合原始数据见 [results/hardware_metrics.csv](results/hardware_metrics.csv)。

![Artix-7 OOC 综合资源与主频汇总](docs/images/artix7_resources_fmax.png)

## 快速运行

环境要求：ModelSim SE-64、Vivado 2022.2、Icarus Verilog、Python 3（`numpy`、`matplotlib`）。

```powershell
.\scripts\check_cleanroom.ps1   # 敏感词扫描 + Markdown 检查 + iverilog -Wall
.\scripts\run_sim.ps1           # 编译 Lint + 3 个单元测试 + UVM 1.2 + vcover 覆盖率
.\scripts\run_synth.ps1         # 运行 Vivado Artix-7 OOC 综合 + 刷新图表与 CSV
```

## DO-254 文档

- [硬件需求规范 (HRD)](docs/do254/HRD_REQUIREMENTS.md)
- [硬件设计说明 (HDD CN)](docs/do254/HDD_ARCHITECTURE_CN.md) | [English (HDD EN)](docs/do254/HDD_ARCHITECTURE.md)
- [硬件验证计划 (HVP)](docs/do254/HVP_VERIFICATION_PLAN.md)
- [需求验证追踪矩阵 (HRVM)](docs/do254/HRVM_TRACEABILITY.md)
- [DO-254 RTL 编码规范核查表](docs/do254/CODING_STANDARD.md)

## 参考资料

1. RTCA DO-254 / EUROCAE ED-80, *Design Assurance Guidance for Airborne Electronic Hardware*, 2000.
2. ARM Ltd., *AMBA 3 APB Protocol Specification v1.0 (IHI 0024B)*.
3. NXP Semiconductors, *UM10204: I2C-bus Specification and User Manual*, Rev. 7.0, 2021.
4. Motorola, *M68HC11 Reference Manual (SPI Section 8)*.
5. C. E. Cummings, *"Clock Domain Crossing (CDC) Design & Verification Techniques Using SystemVerilog"*, SNUG Boston, 2008.

## 开源许可

[MIT License](LICENSE)
