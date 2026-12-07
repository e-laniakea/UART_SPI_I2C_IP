# UART_SPI_I2C_IP

**I²C 故障恢复：** 要求卡线能超时时，应配置非零看门狗。STOP 完成需先观察到滤波后的 STOP 边沿，再等待空闲间隔。本机持有总线时若超时或发生 FSM 故障，先禁用主机并清空过期命令；从系统侧确认没有其他主机持有总线、两线均已释放，再写 `ERR_CLR` 的 bit 2 或 7，最后重新使能。此操作只清除本机残留的占用记录，不能释放被外设拉低的引脚。不会仅凭两线为高解除外部 START；仲裁丢失后仍须等待对方 STOP。

**接口约定：** SPI 从机在首位实际采样时消费 TX 字，字间预装不会提前出队。UART RX 在起始沿锁存位宽与校验格式；共享波特率分频仅在收发均空闲时修改。I²C 已观察到外部 START 时，首次 START 等待对方 STOP，本机持有总线的重复 START 不受此限制；复位后应从空闲总线开始。STOP 的释放和完成分段计时，支持完整 16 位分频范围。主机错误/W1C 位：`0=NACK，1=仲裁丢失，2=超时，4=TX 溢出，5=RX 溢出，6=RX 下溢，7=FSM`，bit 3 保留。

[English](README.md) | [中文文档](README_CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#目录结构)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#仿真验证与代码覆盖率)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20179--267%20MHz-EA580C.svg)](#artix-7-ooc-综合结果)

面向 DO-254 高可靠开发理念的纯 Verilog-2001 **UART、SPI Master/Slave、I2C Master/Slave** 外设 IP 库。统一挂载在 AMBA APB3 总线上，配套故障注入单元测试、UVM 1.2 子系统验证、ModelSim 结构覆盖率与 Artix-7 综合实测。

## IP 核清单与实测指标

| IP 核 | 接口 | 核心特性 | Artix-7 LUTs / FFs | 估算 Fmax | 语句 / 分支 / 状态机状态覆盖率 |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16 倍过采样 3 样本表决、5–8 位、校验/停止位、BIT 环回、错误计数、超时 | 409 / 278 | 237.08 MHz | 94.9% / 93.6% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI 主机 | 4 种 `(CPOL,CPHA)` 模式、8/16/32 位、MSB/LSB、1–8 片选、`cs_hold` 突发、BIT | 265 / 201 | 204.62 MHz | 95.0% / 89.2% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI 从机 | 100% `clk` 同步（`ASYNC_REG`）、4 模式、三态 MISO、TX 下溢与 CS 中止检测 | 261 / 173 | 266.74 MHz | 92.9% / 89.2% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + 开漏 | Std/Fast/Fm+、命令 FIFO、ReSTART 读、从机拉伸等待、`arb_lost`、`bus_timeout` | 447 / 262 | 179.08 MHz | 86.6% / 86.7% / 100.0% |
| **`i2c_slave_apb_top`** | APB3 + 开漏 | 7 位可配地址、3 拍去毛刺、START/ReSTART/STOP、SCL 时钟拉伸、超时恢复 | 335 / 204 | 205.38 MHz | 84.7% / 85.4% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b 地址) | 集成全部 5 核（`0x000..0x4FF`）+ 错址 `pslverr` + `irq_vec[4:0]` | 1747 / 1118 | 179.08 MHz | 90.8% / 89.5% / 100.0%（整库） |

全部 6 个综合顶层在 Artix-7（`xc7a35tcpg236-1`）上均实现 **0 BRAM、0 Latch**。

## DO-254 工程设计准则

1. **单时钟域全同步**：无内部派生或门控时钟；SPI/I2C 从机 100% 同步于主时钟 `clk`，UART 波特率仅使用单周期 `tick_16x` 使能脉冲。
2. **端口同步与复位桥**：每个 `*_apb_top` 均例化异步断言/同步释放复位桥 `do254_rst_sync` 并输出 `rst_busy` 门控总线写操作；全部外部输入经 `do254_sync_ff`（`ASYNC_REG = TRUE`、`SHREG_EXTRACT = NO`）。
3. **数字去毛刺**：I2C `scl_i`/`sda_i` 经 3 级一致性滤波器 `do254_glitch_filter`，UART `rxd` 经 16 倍 3 样本多数表决并过滤虚假起始位毛刺。
4. **安全自恢复状态机**：所有协议 FSM 显式保留未用状态编码，`default` 分支清零输出、恢复至 `ST_IDLE` 并锁存粘性 `fsm_err`（`STATUS[23]`）。
5. **分离式开漏与 BIT 自检**：核心内部零 `inout` 端口（采用 `*_i` / `*_o` / `*_oe_n`）；UART 与 SPI Master 提供片内 `CTRL[3]` 自检环回。

详细架构图、寄存器位域及历史缺陷整改清单见 [`docs/do254/HDD_ARCHITECTURE_CN.md`](docs/do254/HDD_ARCHITECTURE_CN.md)。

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
│   ├── unit/                    # tb_uart、tb_spi、tb_i2c（功能 + 故障注入 + SEU 强置）
│   └── uvm/                     # UVM 1.2 验证环境、计分板、覆盖率与子系统测试
├── bench/                       # Vivado OOC 综合脚本与报告解析/绘图脚本
├── scripts/                     # run_sim.ps1、run_synth.ps1、check_cleanroom.ps1
├── results/                     # coverage_summary.txt、hardware_metrics.csv
└── docs/
    ├── do254/                   # HRD、HDD (中/英)、HVP、HRVM、CODING_STANDARD
    └── images/                  # artix7_resources_fmax.png
```

## APB3 地址映射与通用 CSR

`serial_subsys_apb_top` 地址划分（`paddr[11:0]`）：`0x000` UART、`0x100` SPI Master、`0x200` SPI Slave、`0x300` I2C Master、`0x400` I2C Slave（`0x500..0xFFF` 返回 `pslverr = 1`）。

| 偏移 | 寄存器 | 权限 | 说明 |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | 核识别码（`0x55410100` / `0x53500100` / `0x53530100` / `0x49320100` / `0x49530100`） |
| `0x04` | `CTRL` | RW | `[0]` 使能、`[1]` TX 清空、`[2]` RX 清空、`[3]` 环回、`[4]` 清错计数、`[5]` 模式开关 |
| `0x08` | `CFG` | RW | 波特率/分频/预分频及位宽、极性、从机地址 |
| `0x0C` | `STATUS` | RO | `[1:0]` 忙标志、`[9:2]` FIFO 状态、`[23:16]` 粘性错误（`[23]` = `fsm_err`） |
| `0x10` | `ERR_CLR` | W1C | 写 1 清除 `STATUS[23:16]` 对应错误位 |
| `0x14` | `IRQ_EN` | RW | 中断屏蔽（`[7]` 错误、`[6]` 空闲/超时、`[5:0]` FIFO 水位） |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` 原始中断、`[7:0]` 屏蔽后中断 |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | 写入发送数据（I2C 主机含 `{cmd[12:8], data[7:0]}`） |
| `0x24` | `RX_DATA` | RO | 读取接收数据 |
| `0x28` | `ERR_CNT` | RO | 16 位饱和错误计数器 |
| `0x2C` | `TIMEOUT` | RW | 32 位看门狗超时周期阈值 |

## 仿真验证与代码覆盖率

在 ModelSim SE-64 10.5 下通过 `.\scripts\run_sim.ps1` 运行：
- **`tb_uart`（PASS）**：`5–8` 位、奇偶/无校验、`1/2` 停止位、BIT 环回、16 字节突发、起始位窄毛刺抑制、校验/帧错误/Break 故障注入，以及 `uart_tx`/`uart_rx` 非法状态 `3'd7` SEU 恢复。
- **`tb_spi`（PASS）**：Master↔Slave 覆盖 4 种 `(CPOL, CPHA)`、MSB/LSB、多片选、`cs_hold` 突发（`CPHA=0/1`）、BIT 环回、从机下溢、片选提前拉高中止，以及主从 FSM 非法状态 SEU 恢复。
- **`tb_i2c`（PASS）**：真实开漏线与上拉总线，覆盖 Std/Fast/Fm+、多字节读写、Repeated-START 读寄存器、从机 SCL 时钟拉伸、1 拍毛刺抑制、NACK 处理、多主机仲裁丢失 `arb_lost`、SCL 卡死超时 `bus_timeout` 恢复，以及主从 SEU 恢复。
- **`serial_uvm_tb`（PASS）**：UVM 1.2 APB Agent + 计分板并发校验 24 笔多外设传输，APB 槽位与读写功能覆盖率 **100.00%**。
- **`vcover` 合并代码覆盖率（[results/coverage_summary.txt](results/coverage_summary.txt)）**：语句 **90.8%**（`1021/1125`）、分支 **89.5%**（`573/640`）、FSM 状态 **100.0%**（`42/42`）、FSM 跳转 **71.7%**（`66/92`）。

## Artix-7 OOC 综合结果

Vivado 2022.2 面向 `xc7a35tcpg236-1`、`100 MHz`（`10.0 ns`）约束的综合原始数据见 [results/hardware_metrics.csv](results/hardware_metrics.csv)。

![Artix-7 OOC 综合资源与主频汇总](docs/images/artix7_resources_fmax.png)

## DO-254 文档包

- [硬件需求规范 (HRD)](docs/do254/HRD_REQUIREMENTS.md)
- [硬件设计说明 (HDD CN)](docs/do254/HDD_ARCHITECTURE_CN.md) | [English (HDD EN)](docs/do254/HDD_ARCHITECTURE.md)
- [硬件验证计划 (HVP)](docs/do254/HVP_VERIFICATION_PLAN.md)
- [需求验证追踪矩阵 (HRVM)](docs/do254/HRVM_TRACEABILITY.md)
- [DO-254 RTL 编码规范核查表](docs/do254/CODING_STANDARD.md)

## 快速复现

依赖环境：ModelSim SE-64、Vivado 2022.2、Icarus Verilog、Python 3（`numpy`、`matplotlib`）。

```powershell
.\scripts\check_cleanroom.ps1   # 敏感词脱敏扫描 + Markdown 检查 + iverilog -Wall
.\scripts\run_sim.ps1           # 编译 Lint + 3 个故障注入单元 + UVM 1.2 + vcover 报告
.\scripts\run_synth.ps1         # 运行 Vivado Artix-7 OOC 综合 + 生成图表/CSV
```

## 参考资料

1. RTCA DO-254 / EUROCAE ED-80, *Design Assurance Guidance for Airborne Electronic Hardware*, 2000.
2. ARM Ltd., *AMBA 3 APB Protocol Specification v1.0 (IHI 0024B)*.
3. NXP Semiconductors, *UM10204: I2C-bus Specification and User Manual*, Rev. 7.0, 2021.
4. Motorola, *M68HC11 Reference Manual (SPI Section 8)*.
5. C. E. Cummings, *"Clock Domain Crossing (CDC) Design & Verification Techniques Using SystemVerilog"*, SNUG Boston, 2008.

## 开源许可

[MIT License](LICENSE)
