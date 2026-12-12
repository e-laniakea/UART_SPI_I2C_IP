# UART_SPI_I2C_IP

[English](README.md) | [中文文档](README_CN.md)

## Vivado 2022.2 开发板示例

[打开 serial_demo.xpr](demo/prj/serial_demo.xpr) · [工程与引脚说明](demo/README.md) · [分组实测](demo/measurements/groups.csv) · [逐项结果](demo/measurements/comparison.csv)

完整克隆仓库后，用 Vivado 打开 `demo/prj/serial_demo.xpr`。目标为达芬奇 Pro A7-A 35T（`xc7a35tfgg484-2`），板载时钟 50 MHz。也可从 `demo` 目录执行 `vivado -mode batch -source build.tcl` 重建。运行 `python -B demo/sim/check.py` 可在本仓库根目录检查基础工程的后端逻辑。

9 个回归位流、5,828 条记录。包括 360 项 UART 短脉冲、100 项 I²C 异速仲裁和 2,728 项 SPI 检查。速率扫描由片内对端产生。 [回归命令与依赖](demo/STANDALONE.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL: Verilog-2001](https://img.shields.io/badge/HDL-Verilog--2001-0E7490.svg)](#目录结构)
[![UVM 1.2](https://img.shields.io/badge/Verification-UVM%201.2%20%2B%20SEU%20Pass-16A34A.svg)](#仿真验证与覆盖率)
[![Artix-7](https://img.shields.io/badge/Vivado-Artix--7%20OOC-EA580C.svg)](#artix-7-综合结果)

**UART、SPI 主从机、I2C 主从机** 均采用可综合的 Verilog-2001 和统一的 AMBA APB3 寄存器接口。五个外设既可独立实例化，也可通过子系统访问。下表列出数字仿真与独立综合（OOC）结果。

[SPI 和 I²C 实板对照](demo/measurements/bus_comparison.csv) · [修改及复测方法](demo/rev4/README_CN.md)

SPI 的 SCLK 在切换极性后提前一拍稳定。I²C 主机发送 NACK 却采到 ACK 时会报告仲裁丢失并释放总线。保留原接口。SPI 2,728 组和 I²C 171 组与 FPGA 一致，含 328 组新增边界用例。板载 Flash 和 EEPROM 只读测试另列。

[UART 实测明细](demo/measurements/comparison.csv) · [修复前的边界仿真](tb/edge_review/README_CN.md)

## 包含的 IP 核与实测数据

| IP 核 | 接口 | 核心功能 | Artix-7 LUTs / FFs | 估算主频 | 语句 / 分支 / 状态机状态覆盖率 |
|---|---|---|---:|---:|---:|
| **`uart_apb_top`** | APB3 + TX/RX | 16 倍过采样 3 样本表决、5-8 位、校验/停止位、BIT 环回、错误计数、超时 | 491 / 322 | 137.16 MHz | 90.0% / 91.9% / 100.0% |
| **`spi_master_apb_top`** | APB3 + SPI 主机 | 4 种 `(CPOL,CPHA)` 模式、8/16/32 位、MSB/LSB、1-8 片选、`cs_hold`、BIT | 369 / 257 | 147.51 MHz | 98.4% / 95.1% / 100.0% |
| **`spi_slave_apb_top`** | APB3 + SPI 从机 | 4 模式、MISO 直接释放、片选超时、TX 下溢与片选中止检测 | 325 / 221 | 142.25 MHz | 95.1% / 93.6% / 100.0% |
| **`i2c_master_apb_top`** | APB3 + 开漏 | Std/Fast/Fm+、命令 FIFO、ReSTART 读、时钟延展等待、`arb_lost`、`bus_timeout` | 811 / 348 | 130.77 MHz | 97.4% / 94.0% / — |
| **`i2c_slave_apb_top`** | APB3 + 开漏 | 7 位可配地址、3 拍去毛刺、START/ReSTART/STOP、SCL 延展、超时恢复 | 389 / 213 | 194.93 MHz | 84.0% / 87.5% / 100.0% |
| **`serial_subsys_apb_top`** | APB3 (12b 地址) | 集成全部 5 核（`0x000..0x4FF`）+ 错址 `pslverr` + `irq_vec[4:0]` | 2397 / 1353 | 130.77 MHz | 93.5% / 93.1% / 100.0% |

6 个顶层在 Artix-7（`xc7a35tcpg236-1`）上全部为 **0 BRAM、0 Latch**。

## 主要特性

- 数据通路和状态机统一使用 `clk`。UART 用单周期 `tick_16x` 使能和三点表决。I2C 采用分离式开漏接口，默认连续 3 拍一致才更新输入。
- [公共 APB 寄存器模块](rtl/common/serial_apb_regs.v)统一处理复位、FIFO 读写脉冲、中断和寄存器访问。默认复位桥异步置位、同步释放。复位尚未释放时，被选外设拉低 `PREADY`，主机需保持 ACCESS 请求直至首个就绪时钟沿。
- 六个协议状态机采用显式独热编码，最小汉明距离为 2。非法状态通过恢复分支回到空闲，并锁存 `STATUS[23]`。保护范围限于状态编码，未覆盖数据、计数器及全部多位翻转。

三层架构与寄存器细节见 [`docs/do254/HDD_ARCHITECTURE_CN.md`](docs/do254/HDD_ARCHITECTURE_CN.md)。

## APB3 地址与寄存器

子系统使用 `paddr[11:0]` 寻址。UART、SPI 主机、SPI 从机、I2C 主机和 I2C 从机的基地址依次为 `0x000`、`0x100`、`0x200`、`0x300`、`0x400`。未映射的 `0x500..0xFFF` 返回 `PSLVERR=1`。

| 偏移 | 寄存器 | 权限 | 说明 |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | 核识别码（`0x55410100` / `0x53500100` / `0x53530100` / `0x49320100` / `0x49530100`） |
| `0x04` | `CTRL` | RW | `[0]` 使能、`[1]` TX 清空、`[2]` RX 清空、`[3]` 环回、`[4]` 清错计数、`[5]` 模式开关、`[6]` I2C 主机总线清除请求 |
| `0x08` | `CFG` | RW | 波特率/分频/预分频以及位宽、极性、从机地址配置 |
| `0x0C` | `STATUS` | RO | `[1:0]` 忙标志、`[9:2]` FIFO 状态、`[23:16]` 粘性错误（`[23]` = `fsm_err`） |
| `0x10` | `ERR_CLR` | W1C | 第 `n` 位写 1 清除 `STATUS[16+n]`。同拍出现新错误时优先置位。 |
| `0x14` | `IRQ_EN` | RW | 中断屏蔽（`[7]` 错误、`[6]` 空闲/超时、`[5:0]` FIFO 水位） |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` 原始中断、`[7:0]` 屏蔽后中断 |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | 写入发送 FIFO。I2C 主机使用 `{cmd[12:8], data[7:0]}` 或独立的总线清除命令 `0x2000`。 |
| `0x24` | `RX_DATA` | RO | 读取接收数据 |
| `0x28` | `ERR_CNT` | RO | 16 位饱和错误计数器 |
| `0x2C` | `TIMEOUT` | RW | 32 位阈值，单位为 `clk` 周期。复位值 0 关闭常规超时监测。 |

## 集成与故障恢复

### UART

UART 兼容旧整数模式，`CFG[15:0]` 为 D，`CFG[28:21]` 为 F，平均波特率为 `f_clk / (16 × (D + 1 + F/256))`。原分频设置 F=0 时保持原时序。位 29 和 30 保留为 0。仅当 `CFG[31]` 与 `CFG[20]` 同时为 1 时，接收端严格检查第二停止位。首停止位低则报帧错并等待高电平。第二停止位缺失时丢弃该帧并检查被占用位置上的下一起始位。分频字段仅在空闲时更新。

发送中清除 `CTRL[0]` 后，TX 发完当前帧再停，RX 回到空闲。未清空的排队字节在重新使能后继续发送。清空 FIFO 优先于装载队首。BIT 环回（`CTRL[3]`）在外部 RXD 同步器**之后**选择内部 TXD，片内环回的延迟相应缩短。

RX FIFO 有未读数据且没有新帧或读取操作时，`TIMEOUT=N` 在连续使能并空闲 N 拍后置位 `STATUS[22]`。读空或清空 RX 后写 `ERR_CLR=0x40`。若仍有未读数据，超时事件可每 N 拍再次触发。

### SPI

- 主机支持 1–8 路片选。有待发数据且 `CFG[21:19] >= NUM_CS` 时，所有 CS 保持高电平，队首保留，`STATUS[22]` 置位。修正片选，或禁用并清空 TX，再写 `ERR_CLR=0x40`。
- 外部 MISO 模式的半周期为 `1 + max(CFG[15:0], SYNC_STAGES)` 拍。下限仅补偿同步链，还需为从机输出和板级延迟留余量。本库两级同步的主从机互连时，分频字段至少取 5。BIT 环回保留原分频值，包括 0 和 1。
- 片选有效期间保持模式和位序，主机同时锁定分频和环回选择。启用 `CTRL[5]` 连发后，禁用、取消保持、更换片选目标或 TX 队列为空或清空都会在字边界结束本次片选。从机在同步选中后使能 MISO，原始 CS 拉高直接关闭输出。集成时需约束该输出关闭路径。
- 主从 APB 外设均使用 `TIMEOUT` 限制 CS 连续低电平时长，含字间空隙。超时置位 `STATUS[21]`，丢弃未完成的字。主机拉高 CS 并等待退出间隔。从机释放 MISO，待同步检测到取消片选后再响应。写 `ERR_CLR=0x20` 清除标志。直接实例化 `spi_master_core`、`spi_slave_core` 时原端口保持不变，超时关闭，带 `_ext` 后缀的扩展模块提供 `timeout_cycles` 输入。

### I2C

| 50 MHz、默认同步和滤波级数 | `CFG[15:0]` | 无延展时的标称 SCL 周期 | 低 / 高电平 |
|---|---:|---:|---:|
| 标准模式 | 124 | 10 µs | 5 / 5 µs |
| 快速模式 | 30 | 2.5 µs | 1.3 / 1.2 µs |
| 快速增强模式 | 12 | 1 µs | 0.5 / 0.5 µs |

主机分别控制低电平、高电平、START、STOP 和总线空闲时间。小于 12 的配置按 12 处理。改变系统时钟、滤波级数或线路上升时间后需重新核算。从机仅对 RX FIFO 实际接收的字节应答，写入最后一个可用位置也会 ACK。TX 缺数导致时钟延展时，补数后先设置 SDA，等待 13 拍才释放 SCL。

- 首条命令需带 START，READ 和 WRITE 互斥，读后 NACK 必须与 READ 配合。非法命令置位 `STATUS[19]`，写 `ERR_CLR=0x08` 清除。传输中遇到非法续传命令会尝试发出 STOP。
- `STATUS[0]` 表示本地主机忙，`STATUS[1]` 跟踪 START 到 STOP，包括其他主机的传输。禁用可释放两条线。看门狗非零时，续传命令等待超时会尝试 STOP，即使清理再次阻塞也只记一次超时。主机超时置位 `STATUS[18]`，从机延展超时置位 `STATUS[20]`。本地故障后若两线已高，可禁用并清空 TX，在空闲时清除超时或状态机错误。已观察到的其他主机传输仍受保护。
- 可在两笔事务之间单独写入 `TX_DATA=0x2000`，将总线清除命令排入队列。主机空闲且 TX 为空时也可写 `CTRL=0x61`，同时使能、开启遇 NACK 停止并脉冲触发第 6 位，勿同时清空 TX。SCL 为低或已识别其他主机占用时拒绝执行。最多输出 9 个脉冲，SDA 释放后发出 STOP，仍为低则报告超时。`TIMEOUT=0` 时恢复等待仍有 50,000 拍的上限。

## 目录结构

```text
UART_SPI_I2C_IP/
├── rtl/
│   ├── common/                  # serial_apb_regs、同步器、去毛刺滤波器及 FIFO
│   ├── uart/                    # uart_baud_gen、uart_tx、uart_rx、uart_core、uart_apb_top
│   ├── spi/                     # spi_master_{core,apb_top}、spi_slave_{core,apb_top}
│   ├── i2c/                     # i2c_master_{core,apb_top}、i2c_slave_{core,apb_top}
│   └── serial_subsys_apb_top.v  # 5 核集成 APB3 子系统顶层
├── constraints/                 # serial_ip_timing.xdc
├── tb/
│   ├── common/apb_bfm.sv        # APB3 主机 BFM 与协议断言
│   ├── unit/                    # 7 套定向测试，含时序检查和故障注入
│   ├── formal/                  # 公共模块的形式化断言
│   └── uvm/                     # UVM 1.2 验证环境、计分板、覆盖率与子系统测试
├── bench/                       # Vivado OOC 综合脚本与报告解析/绘图脚本
├── scripts/                     # 仿真、综合、网表检查、形式验证和变异测试
├── results/                     # 覆盖率、综合数据和验证摘要
└── docs/
    ├── do254/                   # HRD、HDD (中/英)、HVP、HRVM、CODING_STANDARD
    └── images/                  # artix7_resources_fmax.png
```

## 仿真验证与覆盖率

[ModelSim SE-64 10.5 回归脚本](scripts/run_sim.ps1)运行的 8 套测试[全部通过](results/regression.txt)。其中 3 套协议单元测试还会注入非法状态编码。

| 测试 | 主要检查内容 |
|---|---|
| `tb_uart` | 5–8 位、校验、1/2 停止位、BIT、突发、±2.08% 频偏、毛刺、帧错误和持续低电平 |
| `tb_spi` | 4 种模式、两种位序、片选保持、高速 BIT、下溢和提前取消片选 |
| `tb_i2c` | 重复 START、时钟延展、接收容量、NACK、仲裁丢失、队列清理和超时恢复 |
| `tb_i2c_recovery` | 引脚时序、非法命令、STOP 阻塞、总线清除、其他主机保护和禁用 |
| `tb_uart_spi_limits` | UART 发完再停与恢复、64 种片选组合、分频下限、超时、写 1 清除、切换片选和释放 MISO |
| `tb_bus_timing` | 复位后首次 APB 写入、1 ns 延时 SPI 外环、I2C 低电平、START 保持及 STOP 建立时间 |
| `tb_serial_edges` | 8 路片选、同时使能和清空、SPI 引脚外环、UART 禁用、I2C 缺命令和延展释放 |
| `serial_uvm_tb` | UVM 1.2 APB 代理与计分板，校验 24 笔子系统传输，APB 功能覆盖率 100.00% |

按[源文件覆盖报告](results/coverage_summary.txt)汇总，语句 **93.5%** (852/911)，分支 **93.1%** (499/536)，状态 **100.0%** (26/26)，状态转换 **68.3%** (41/60)。前五行只统计对应协议文件，子系统行包含公共模块。ModelSim 没有为 I²C 主机提取状态覆盖项，表中以横线标出。状态覆盖率只针对工具识别出的 5 个状态机。见[仿真记录](results/regression.txt)。

### 协议级 UVM 补充回归

新增的 [SPI 与 I²C 边界 UVM](tb/uvm_edges/bus_edges.sv)另有 280 和 48 组。每组均使用仿真轨迹在 FPGA 上核对三轮，详见[逐项对照](demo/measurements/bus_comparison.csv)。

原 8 组含 7 个定向测试台和 1 个子系统 UVM 测试。其 APB 覆盖率只统计槽位、读写、IRQ 分组及指定交叉。2026-12-12 追加的 3 个 UVM 测试在 50 MHz 下通过 UART 240、SPI 2448、I²C 123 个组合。[覆盖范围与复现方法](tb/uvm_matrix/README_CN.md)列出收发和故障检查，[仿真数据](results/bus_matrix)提供对应 CSV 和图表。

[UART 实测明细](demo/measurements/comparison.csv) · [寄存器与测试方法](demo/rev4/README_CN.md) · [修复前的 SPI 和 I²C 记录](tb/edge_review/README_CN.md)

50 MHz 标称速率仿真和片内重放均通过 504 组。CH340 配对设置三轮通过 480 组，3125000 波特的 24 组被驱动拒绝。直接使用标称分频三轮全对 442 组。两个配对档位与真实波特率见报告。

## Artix-7 综合结果

Vivado 2022.2 对 6 个顶层使用 `xc7a35tcpg236-1` 和 `100 MHz`（`10.0 ns`）时钟约束，详见[综合数据](results/hardware_metrics.csv)。主频由综合时序余量估算。确定板级工作频率前需补充实际 I/O 延迟约束并检查布局布线后时序。

[XDC](constraints/serial_ip_timing.xdc) 将异步例外限定为外部输入到同步器第一级，以及复位端口到复位桥。后续同步级和片内环回仍需满足时序。在 `build/synth_reports` 中可按顶层查看 `*.check.rpt` 和 `*.exceptions.rpt`。

综合后，[check_fsm.py](scripts/check_fsm.py) 检查独热状态寄存器和错误标志存储单元，用 Icarus 和 UNISIM 在子系统功能网表中逐位强制翻转状态输出。[294 组注入](results/fsm_netlist.txt)均验证了返回空闲、`STATUS[23]` 置位与写 1 清除。其他数据通路寄存器保持空闲，因此覆盖的是编码恢复逻辑，未重放每一笔进行中的协议事务。

[Yosys SAT 归纳证明](results/formal_summary.txt)覆盖 2/3 级复位释放、输入同步与滤波，以及位宽 8、深度 4/16 的 FIFO。[变异测试](results/mutation_summary.txt)在公共模块临时副本上逐一引入 14 种改动，全部在 10 个采样步内找到可达反例。数字模型未覆盖模拟亚稳态和板级延迟，证明范围限于上述公共模块。

子系统建立和保持裕量分别为 +2.353 ns 和 +0.130 ns。OOC 检查中 55 个输入和 52 个输出没有板级延迟约束。

![Artix-7 OOC 综合资源与主频汇总](docs/images/artix7_resources_fmax.png)

## 快速运行

使用 ModelSim SE-64、Vivado 2022.2、Icarus Verilog 和 Python 3.9 以上版本（`numpy`、`matplotlib`）。形式验证和变异测试还需要 Yosys 或 `yowasp-yosys`。

```powershell
.\scripts\check_cleanroom.ps1   # 敏感词扫描 + Markdown 检查 + iverilog -Wall
.\scripts\run_sim.ps1           # ModelSim 8 套测试及 vcover 合并覆盖率
.\scripts\run_synth.ps1         # OOC 综合、图表与 CSV、子系统网表状态机检查
python scripts/run_formal.py    # 公共模块 SAT 归纳证明
python scripts/run_mutation.py  # 检查上述断言能否捕获引入的错误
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
