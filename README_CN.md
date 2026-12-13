# UART_SPI_I2C_IP

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

可综合 Verilog-2001 编写的 **UART、SPI 主从机与 I2C 主从机** 外设 IP 库，统一使用 AMBA APB3 总线接口。既可按单核例化，也可通过 5 槽位集成顶层 `serial_subsys_apb_top` 挂载；仓库内置基于 Vivado 2022.2 的 Artix-7 35T 实板示例工程（见 [`demo/`](demo/README.md)）。

## 包含的 IP 核与 Artix-7 综合数据

基于 Vivado 2022.2 对 `xc7a35tcpg236-1` 在 100 MHz（`10.0 ns`）下运行 Out-of-Context（OOC）综合，6 个顶层全部为 `0` BRAM、`0` Latch（[`results/hardware_metrics.csv`](results/hardware_metrics.csv)）。集成子系统建立与保持裕量分别为 `+2.353 ns` 和 `+0.130 ns`。

| IP 核 | 接口 | 核心功能 | Artix-7 LUTs / FFs | 估算主频 | 语句 / 分支 / 状态机状态覆盖率 |
|---|---|---|---:|---:|---:|
| `uart_apb_top` | APB3 + TX/RX | 16 倍过采样 3 样本表决、5–8 位、校验/停止位、BIT 环回、超时 | 491 / 322 | 137.16 MHz | 90.0% / 91.9% / 100.0% |
| `spi_master_apb_top` | APB3 + SPI 主机 | 4 种 `(CPOL,CPHA)` 模式、8/16/32 位、MSB/LSB、1–8 片选、`cs_hold`、BIT | 369 / 257 | 147.51 MHz | 98.4% / 95.1% / 100.0% |
| `spi_slave_apb_top` | APB3 + SPI 从机 | 4 模式、MISO 直接释放、片选超时、TX 下溢与片选中止检测 | 325 / 221 | 142.25 MHz | 95.1% / 93.6% / 100.0% |
| `i2c_master_apb_top` | APB3 + 开漏 | Std/Fast/Fm+、命令 FIFO、ReSTART 读、时钟延展、`arb_lost`、超时 | 811 / 348 | 130.77 MHz | 97.4% / 94.0% / — |
| `i2c_slave_apb_top` | APB3 + 开漏 | 7 位可配地址、3 拍去毛刺、START/ReSTART/STOP、SCL 延展、超时 | 389 / 213 | 194.93 MHz | 84.0% / 87.5% / 100.0% |
| `serial_subsys_apb_top` | APB3 (12b 地址) | 集成全部 5 核（`0x000..0x4FF`）+ 错址 `pslverr` + `irq_vec[4:0]` | 2397 / 1353 | 130.77 MHz | 93.5% / 93.1% / 100.0% |

![Artix-7 OOC 综合资源与主频汇总](docs/images/artix7_resources_fmax.png)

## 架构与协议特性

- 所有数据通路与状态机均在单主时钟 `clk` 下运行，复用 [公共 APB 寄存器模块](rtl/common/serial_apb_regs.v) 与异步置位/同步释放复位桥 `do254_rst_sync`（复位期间通过 `PREADY=0` 阻塞传输）；6 个协议状态机采用最小汉明距离为 2 的显式独热编码，非法状态自动复归空闲并锁存 `STATUS[23]`。
- UART 支持 16 倍过采样三点表决与小数波特率分频（`CFG[15:0]` 整数部分 + `CFG[28:21]` 分数部分 `/256`，建议空闲时更新）、5–8 位数据位、奇偶校验、1/2 位停止位（同时置位 `CFG[31]` 与 `CFG[20]` 可严格核验第二停止位）、内部环回（`CTRL[3]`）以及 RX 空闲超时中断（`STATUS[22]`）。
- SPI 支持全部 4 种 `(CPOL, CPHA)` 模式、1–8 路片选（越界片选置位 `STATUS[22]`）、`cs_hold` 连发、原始 `CS_n` 拉高直接释放 MISO 与连续低电平超时看门狗（`STATUS[21]`；外部从机半周期下限 `1 + max(CFG[15:0], SYNC_STAGES)` 拍，BIT 模式保留原始分频）。I2C 采用分离式开漏端口（`*_i`/`*_o`/`*_oe_n`）和 3 拍一致性去毛刺滤波器，50 MHz 下 `CFG[15:0]` 取 `124` / `30` / `12` 对应 100k / 400k / 1M 模式，支持时钟延展、多主仲裁丢失检测以及 9 脉冲总线释放恢复（`TX_DATA=0x2000` 或 `CTRL=0x61`）。

分层架构与完整 CSR 寄存器位域说明见 [`docs/do254/HDD_ARCHITECTURE_CN.md`](docs/do254/HDD_ARCHITECTURE_CN.md)。

## APB3 地址与寄存器映射

在 `serial_subsys_apb_top` 中，`paddr[11:8]` 译码分配为：`0x000` UART、`0x100` SPI 主机、`0x200` SPI 从机、`0x300` I2C 主机、`0x400` I2C 从机（`0x500..0xFFF` 返回 `PSLVERR=1`）。

| 偏移 | 寄存器 | 权限 | 说明 |
|---|---|---|---|
| `0x00` | `IP_ID` | RO | 核识别码（`0x55410100` / `0x53500100` / `0x53530100` / `0x49320100` / `0x49530100`） |
| `0x04` | `CTRL` | RW | `[0]` 使能、`[1]` TX 清空、`[2]` RX 清空、`[3]` 环回、`[4]` 清错计数、`[5]` 模式开关、`[6]` I2C 总线清除 |
| `0x08` | `CFG` | RW | 波特率/分频/预分频及位宽、极性、从机地址配置 |
| `0x0C` | `STATUS` | RO | `[1:0]` 忙/总线占用标志、`[9:2]` FIFO 状态水位、`[23:16]` 粘性错误（`[23]` = `fsm_err`） |
| `0x10` | `ERR_CLR` | W1C | 写 1 清除 `STATUS[23:16]` 对应错误标志 |
| `0x14` | `IRQ_EN` | RW | 中断屏蔽（`[7]` 错误、`[6]` 空闲/超时、`[5:0]` FIFO 水位） |
| `0x18` | `IRQ_STAT` | RO | `[15:8]` 原始中断、`[7:0]` 屏蔽后中断 |
| `0x1C` | `FIFO_LVL` | RO | `{tx_count[15:0], rx_count[15:0]}` |
| `0x20` | `TX_DATA` | WO | 写入发送数据（I2C 主机含 `{cmd[12:8], data[7:0]}` 及 `0x2000` 总线清除命令） |
| `0x24` | `RX_DATA` | RO | 读取接收数据 |
| `0x28` | `ERR_CNT` | RO | 16 位饱和错误计数器 |
| `0x2C` | `TIMEOUT` | RW | 32 位超时阈值（单位 `clk` 周期，为 `0` 时关闭常规超时） |

## 接口时序

接线前可先查看下列典型时序。 [完整时序手册 (17)](docs/TIMING_DIAGRAMS_CN.md) · [WaveJSON](docs/timing/src/)

### [UART-01 · 发送一个 8N1 字节](docs/TIMING_DIAGRAMS_CN.md#uart-01)

![UART-01 · 发送一个 8N1 字节](docs/timing/svg/uart-01.svg)

每格一个位时间，不是一个系统时钟。起始位拉低，随后低位先发，停止位与空闲均为高。写 TX FIFO 只是排队，不能把写入时刻当作起始沿。

### [SPI-01 · SPI 模式 0 全双工](docs/TIMING_DIAGRAMS_CN.md#spi-01)

![SPI-01 · SPI 模式 0 全双工](docs/timing/svg/spi-01.svg)

上升沿采样，下降沿切换。第一个前沿之前 D7 已须有效。

### [I2C-03 · 重复起始读取寄存器](docs/TIMING_DIAGRAMS_CN.md#i2c-03)

![I2C-03 · 重复起始读取寄存器](docs/timing/svg/i2c-03.svg)

依次下发 05A4、0420、05A5、1A00。Sr 不释放总线即切到读；从机返回 D1。主机在第九时钟释放 SDA 表示 NACK，再发 STOP。RX FIFO 非空后读 RX_DATA。

## Vivado 2022.2 实板示例

工程文件 [`demo/prj/serial_demo.xpr`](demo/prj/serial_demo.xpr) 适配达芬奇 Pro A7-A 35T（`xc7a35tfgg484-2`，50 MHz），也可在 `demo/` 目录执行 `vivado -mode batch -source build.tcl` 重建，或运行 `python -B demo/sim/check.py` 做本地仿真检查。9 组回归位流在板实测共 5,828 条记录全部与仿真一致（包含 360 项 UART 毛刺、2,728 项 SPI 检查、171 项 I2C 检查及 480/504 项 UART 速率扫描）。

详见 [demo/README.md](demo/README.md)、[demo/STANDALONE.md](demo/STANDALONE.md)、[demo/rev4/README_CN.md](demo/rev4/README_CN.md)、[demo/measurements/groups.csv](demo/measurements/groups.csv)、[demo/measurements/comparison.csv](demo/measurements/comparison.csv) 与 [demo/measurements/bus_comparison.csv](demo/measurements/bus_comparison.csv)。

## 仿真验证与快速运行

- ModelSim SE-64 10.5（[`scripts/run_sim.ps1`](scripts/run_sim.ps1)）：`tb_uart`、`tb_spi`、`tb_i2c`、`tb_i2c_recovery`、`tb_uart_spi_limits`、`tb_bus_timing`、`tb_serial_edges` 与 `serial_uvm_tb`（APB 覆盖率 100.00%）8 套测试全部通过（[`results/regression.txt`](results/regression.txt)）；合并代码覆盖率达语句 93.5%（`852/911`）、分支 93.1%（`499/536`）、已识别状态机状态 100.0%（`26/26`）（[`results/coverage_summary.txt`](results/coverage_summary.txt)）。
- 协议级 UVM 扩展回归：50 MHz 下完成 240 组 UART、2,448 组 SPI、123 组 I2C 组合矩阵验证（[`tb/uvm_matrix/README_CN.md`](tb/uvm_matrix/README_CN.md)，[`results/bus_matrix`](results/bus_matrix)），并补充 280 组 SPI 与 48 组 I2C 边界用例（[`tb/uvm_edges/bus_edges.sv`](tb/uvm_edges/bus_edges.sv)）。
- 综合后网表故障注入与形式化检查：使用 Icarus + UNISIM 对子系统网表注入 294 组单比特状态翻转全部自愈（[`scripts/check_fsm.py`](scripts/check_fsm.py)，[`results/fsm_netlist.txt`](results/fsm_netlist.txt)）；公共模块通过 Yosys SAT 归纳证明（[`results/formal_summary.txt`](results/formal_summary.txt)）与 14/14 变异测试（[`results/mutation_summary.txt`](results/mutation_summary.txt)）。

环境需求：ModelSim SE-64、Vivado 2022.2、Icarus Verilog、Python 3.9+（`numpy`、`matplotlib`）及 Yosys 或 `yowasp-yosys`：

```powershell
.\scripts\check_cleanroom.ps1   # 敏感词扫描 + Markdown 检查 + iverilog -Wall
.\scripts\run_sim.ps1           # ModelSim 8 套测试及 vcover 合并覆盖率
.\scripts\run_synth.ps1         # Vivado Artix-7 OOC 综合 + 网表 FSM 检查
python scripts/run_formal.py    # 公共模块 SAT 归纳证明
python scripts/run_mutation.py  # 公共模块变异检出测试
```

## DO-254 文档与参考资料

- DO-254 文档：[HRD](docs/do254/HRD_REQUIREMENTS_CN.md) · [HDD](docs/do254/HDD_ARCHITECTURE_CN.md) · [HVP](docs/do254/HVP_VERIFICATION_PLAN_CN.md) · [HRVM](docs/do254/HRVM_TRACEABILITY_CN.md) · [编码规范](docs/do254/CODING_STANDARD_CN.md)
- 参考规范：RTCA DO-254 / EUROCAE ED-80 (2000)；ARM AMBA 3 APB v1.0 (IHI 0024B)；NXP UM10204 Rev. 7.0 (2021)；Motorola M68HC11 SPI Reference；C. E. Cummings, SNUG Boston 2008。
- 开源许可：[MIT License](LICENSE)
