# 硬件需求验证追踪矩阵（HRVM）

## 2026-12-12 新增检查

**UART-RX-START** · `uart_rx` 在第 7 或 8 号采样点已有两个高票时退出假起始，允许接收后续下降沿。验证接收字节、数量、错误和计数器。

**I2C-M-SYNC** · `i2c_master_core` 按总线高相结束采样，识别共同重复起始，失败方须释放 SCL/SDA，不产生额外 STOP。覆盖地址、数据及读应答仲裁。

见 [UVM 激励](../../tb/rev4/traces.sv) 和 [原始数据及复现步骤](../../demo/rev4/README_CN.md)。接口和寄存器定义保持不变。

[English](HRVM_TRACEABILITY.md) · [需求](HRD_REQUIREMENTS_CN.md) · [验证计划](HVP_VERIFICATION_PLAN_CN.md)

每行列出对应的实现和验证入口。测试名标识检查范围，评审项没有独立动态通过结论。`spi_*_core` 文件同时包含兼容封装与扩展实现。下表模块及约束文件均可在 `rtl/` 或 `constraints/` 中找到。

## 证据索引

- [仿真摘要](../../results/regression.txt)记录七个定向测试及一个 UVM 子系统测试。时序数字来自仿真。APB 功能覆盖仅统计所定义的覆盖点。[结构覆盖报告](../../results/coverage_summary.txt)按文件记录语句、分支、条件和工具识别的状态机覆盖，未识别的项不计作覆盖完成。
- [形式验证](../../results/formal_summary.txt)覆盖复位、输入同步和滤波的 2、3 级配置，以及 8 位、深度 4 和 16 的同步 FIFO。[变异测试](../../results/mutation_summary.txt)在 10 拍内检出 14 个选定变异。两者范围限定于公共模块。
- [FSM 网表注入](../../results/fsm_netlist.txt)覆盖六个协议状态机。按 UART 发送、接收，SPI 主、从，I2C 主、从的顺序，源编码与翻转位置组合分别为 36、36、25、4、144、49，共 294 个。检查空闲恢复、`STATUS[23]` 及写一清零。非空闲源编码由强制赋值建立，其余数据通路保留空闲上下文。
- [综合指标](../../results/hardware_metrics.csv)提供六个顶层的 OOC 资源和时序估算。XDC 与 OOC 的复核依据还包括本地生成的 `*.check.rpt`、`*.exceptions.rpt`、`methodology.rpt`。这些结果不覆盖板级电气时序或亚稳态。

## 公共平台

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-COM-001 | `do254_rst_sync`, `serial_apb_regs`, `serial_subsys_apb_top` | `tb_bus_timing`, `形式验证` |
| REQ-COM-002 | `do254_sync_ff`, `serial_ip_timing.xdc` | `形式验证`, `XDC/OOC` |
| REQ-COM-003 | `do254_glitch_filter` | `tb_i2c`, `形式验证` |
| REQ-COM-004 | `do254_sync_fifo` | `形式验证`, `变异测试`, `serial_uvm_tb` |
| REQ-COM-005 | `serial_apb_regs`, `serial_subsys_apb_top` | `tb_bus_timing`, `serial_uvm_tb`, `OOC` |
| REQ-COM-006 | `serial_apb_regs`, `各协议核` | `tb_uart`, `tb_spi`, `tb_i2c`, `tb_uart_spi_limits` |
| REQ-COM-007 | `uart_tx`, `uart_rx`, `spi_*_core`, `i2c_*_core` | `tb_uart`, `tb_spi`, `tb_i2c`, `FSM` |

## UART

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-UART-001 | `uart_baud_gen` | `tb_uart`, `lint` |
| REQ-UART-002 | `uart_tx` | `tb_uart` |
| REQ-UART-003 | `uart_rx` | `tb_uart` |
| REQ-UART-004 | `uart_rx` | `tb_uart` |
| REQ-UART-005 | `uart_core` | `tb_uart`, `serial_uvm_tb` |
| REQ-UART-006 | `uart_core` | `tb_uart`, `tb_uart_spi_limits` |
| REQ-UART-007 | `uart_core` | `tb_uart_spi_limits` |
| REQ-UART-008 | `uart_core` | `tb_uart`, `代码评审` |
| REQ-UART-009 | `uart_tx`, `uart_rx` | `tb_uart`, `FSM` |
| REQ-UART-010 | `uart_apb_top`, `serial_apb_regs` | `tb_uart_spi_limits`, `serial_uvm_tb` |
| REQ-UART-011 | `uart_core`, `uart_tx`, `uart_rx` | `tb_uart_spi_limits`, `tb_serial_edges` |

## SPI 主机

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-SPIM-001 | `spi_master_core` | `tb_spi` |
| REQ-SPIM-002 | `spi_master_core` | `tb_bus_timing`, `tb_uart_spi_limits` |
| REQ-SPIM-003 | `spi_master_core` | `tb_spi`, `代码评审` |
| REQ-SPIM-004 | `spi_master_core` | `tb_uart_spi_limits`, `tb_serial_edges` |
| REQ-SPIM-005 | `spi_master_core` | `tb_spi`, `tb_uart_spi_limits`, `bus_edges_tb`, [FPGA](../../demo/measurements/bus_comparison.csv) |
| REQ-SPIM-006 | `spi_master_core` | `tb_spi`, `serial_uvm_tb` |
| REQ-SPIM-007 | `spi_master_core` | `tb_spi`, `tb_bus_timing` |
| REQ-SPIM-008 | `spi_master_core` | `tb_spi`, `FSM` |
| REQ-SPIM-009 | `spi_master_apb_top`, `serial_apb_regs` | `tb_spi`, `tb_uart_spi_limits`, `serial_uvm_tb` |
| REQ-SPIM-010 | `spi_master_core`, `spi_master_apb_top` | `tb_uart_spi_limits` |

## SPI 从机

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-SPIS-001 | `spi_slave_core` | `tb_spi`, `XDC/OOC` |
| REQ-SPIS-002 | `spi_slave_core` | `tb_spi`, `serial_uvm_tb` |
| REQ-SPIS-003 | `spi_slave_core` | `tb_uart_spi_limits`, `tb_spi` |
| REQ-SPIS-004 | `spi_slave_core` | `tb_spi` |
| REQ-SPIS-005 | `spi_slave_core` | `tb_spi` |
| REQ-SPIS-006 | `spi_slave_core` | `tb_spi`, `FSM` |
| REQ-SPIS-007 | `spi_slave_core`, `spi_slave_apb_top` | `tb_uart_spi_limits` |

## I2C 主机

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-I2CM-001 | `i2c_master_core` | `tb_i2c`, `OOC` |
| REQ-I2CM-002 | `i2c_master_core` | `tb_i2c`, `形式验证` |
| REQ-I2CM-003 | `i2c_master_core` | `tb_i2c_recovery`, `tb_bus_timing` |
| REQ-I2CM-004 | `i2c_master_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CM-005 | `i2c_master_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CM-006 | `i2c_master_core` | `tb_i2c`, `tb_serial_edges` |
| REQ-I2CM-007 | `i2c_master_core` | `tb_i2c` |
| REQ-I2CM-008 | `i2c_master_core` | `tb_i2c`, `bus_edges_tb`, [FPGA](../../demo/measurements/bus_comparison.csv) |
| REQ-I2CM-009 | `i2c_master_core` | `tb_i2c`, `tb_i2c_recovery`, `tb_serial_edges` |
| REQ-I2CM-010 | `i2c_master_core` | `tb_i2c`, `tb_i2c_recovery` |
| REQ-I2CM-011 | `i2c_master_core` | `tb_i2c`, `FSM` |
| REQ-I2CM-012 | `i2c_master_core` | `tb_i2c_recovery` |
| REQ-I2CM-013 | `i2c_master_apb_top`, `i2c_master_core` | `tb_i2c_recovery`, `tb_bus_timing`, `代码评审` |

## I2C 从机

| 需求编号 | 实现 | 测试或评审 |
|---|---|---|
| REQ-I2CS-001 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CS-002 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CS-003 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb`, `代码评审` |
| REQ-I2CS-004 | `i2c_slave_core` | `tb_i2c`, `tb_serial_edges` |
| REQ-I2CS-005 | `i2c_slave_core` | `代码评审` |
| REQ-I2CS-006 | `i2c_slave_core` | `tb_i2c`, `FSM` |
