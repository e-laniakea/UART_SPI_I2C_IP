# 硬件验证计划（HVP）

## 2026-12-12 新增检查

**UART-RX-START** · `uart_rx` 在第 7 或 8 号采样点已有两个高票时退出假起始，允许接收后续下降沿。验证接收字节、数量、错误和计数器。

**I2C-M-SYNC** · `i2c_master_core` 按总线高相结束采样，识别共同重复起始，失败方须释放 SCL/SDA，不产生额外 STOP。覆盖地址、数据及读应答仲裁。

见 [UVM 激励](../../tb/rev4/traces.sv) 和 [原始数据及复现步骤](../../demo/rev4/README_CN.md)。接口和寄存器定义保持不变。

[English](HVP_VERIFICATION_PLAN.md) · [需求追踪](HRVM_TRACEABILITY_CN.md) · [编码约定](CODING_STANDARD_CN.md)

## 执行顺序与通过条件

在 IP 根目录运行。保留与源代码版本对应的结果，RTL 或约束变更后重新执行。

1. `.\scripts\check_cleanroom.ps1` 检查源码约定，并使用 Icarus Verilog 2005 开启警告编译子系统。
2. `.\scripts\run_sim.ps1` 执行 ModelSim 单元测试和 UVM 1.2。要求每组出现预期通过标志，APB 断言无失败，UVM 错误和致命错误均为零。分别复核[仿真摘要](../../results/regression.txt)和合并的[结构覆盖](../../results/coverage_summary.txt)。APB 功能覆盖只统计已定义的槽位和访问类型。
3. `python scripts/run_formal.py` 和 `python scripts/run_mutation.py` 使用 Yosys SAT。可用原生 Yosys 或安装 Python 包 `yowasp-yosys`。原始设计各组归纳证明均须通过，每个变异须在十个采样步内找到可达反例。编译失败或超时按测试失败处理。
4. `.\scripts\run_synth.ps1` 对五个独立外设和子系统运行 Vivado OOC 综合，随后执行功能网表注入和资源分析。复核锁存器、时序余量及例外路径。Artix-7 `xc7a35tcpg236-1` 综合目标时钟周期为 10 ns。[估算指标](../../results/hardware_metrics.csv)不含布局布线和板级时序。

## 仿真测试

| 测试 | 检查内容 |
|---|---|
| `tb_uart` | 帧格式、连续收发、位周期、波特率偏差、环回、假起始、校验错、帧错、持续低电平和非法状态恢复 |
| `tb_spi` | 四种模式、位序、保持片选、环回、欠载、字中途撤销和非法状态恢复 |
| `tb_i2c` | 地址、重复 START、延展、毛刺、NACK、仲裁、队列清理、超时和非法状态恢复 |
| `tb_uart_spi_limits` | 发送中停用、排队续发、16 拍 RX 空闲超时、片选路数及索引组合、换目标、片选超时、从机重新响应和 MISO 释放 |
| `tb_serial_edges` | 八路片选、使能同时清空、SPI 引脚环回、UART 停用、I2C 缺少命令和延展释放 |
| `tb_bus_timing` | 复位后 APB 首写、SPI 外部和内部环回、I2C 时序、CTRL 恢复脉冲和清空优先 |
| `tb_i2c_recovery` | 数字周期、无效命令、STOP 阻塞、九脉冲上限、重试、保护其他主机事务和停用 |
| `serial_uvm_tb` | 五槽位 APB 访问、无效槽位响应、计分板及中断行为 |

## 证据边界

- [形式验证](../../results/formal_summary.txt)只约束首个采样点复位有效，之后的输入及复位任意。单时钟 `async2sync` 模型检查复位释放延迟、同步数据、滤波判定、FIFO 数据顺序、水位、标志和清空。FIFO 证明跟踪任意固定地址。[变异测试](../../results/mutation_summary.txt)每次只修改临时副本的一处表达式。
- RTL 测试强制状态全零。`scripts/check_fsm.py` 核查保留的独热寄存器，再用 UNISIM 和 Icarus 运行 Vivado 功能网表。逐一设定源编码并翻转一个 Q 位，检查回到空闲，通过 APB 读取并清除 `STATUS[23]`。[网表测试](../../results/fsm_netlist.txt)保持其余数据通路空闲，验证状态译码，不覆盖所有协议交互历史。
- 复核 `build/synth_reports/` 下的 `*.check.rpt`、`*.exceptions.rpt` 和 `methodology.rpt`。确认时序例外只覆盖外部异步输入到同步首级及外部复位到同步器清零端。SPI 从机直接关闭输出的路径需单独复核。物理跨时钟可靠性、焊盘时序、走线延迟、上拉及 I2C 上升时间仍需结合系统分析。

## SPI 与 I²C 补充验证

按[回归说明](../../demo/rev4/README_CN.md)运行矩阵、边界 UVM 和板上回放。要求用例 ID 无缺失、无重复，矩阵字段相符，新增用例的三轮拍数与轨迹相符且零差异。每组单点注错须检出一次。旧逻辑回退的 11 个指定负例须全部报错。真实器件只读结果单列。
