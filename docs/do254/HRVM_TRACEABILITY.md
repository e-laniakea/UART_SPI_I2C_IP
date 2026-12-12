# Hardware requirements verification matrix (HRVM)

## Additional checks, 2026-12-12

**UART-RX-START** · `uart_rx` rejects a false start after two high votes at count 7 or 8 and accepts a subsequent falling edge. Check payload, depth, flags and counters.

**I2C-M-SYNC** · `i2c_master_core` samples at the end of the shared high phase and follows a joint repeated START. The losing controller releases SCL/SDA without an extra STOP. Exercise address, payload and read-response arbitration.

See [UVM stimuli](../../tb/rev4/traces.sv) and [reproduction and evidence](../../demo/rev4/README.md). Ports and register definitions are unchanged.

[中文版](HRVM_TRACEABILITY_CN.md) · [Requirements](HRD_REQUIREMENTS.md) · [Verification plan](HVP_VERIFICATION_PLAN.md)

Each row identifies the implementation and applicable checks. A listed test defines scope. Review items have no separate dynamic pass claim. SPI core files contain both compatibility wrappers and extended implementations. Module and constraint names refer to `rtl/` and `constraints/`.

## Evidence index

- [Regression](../../results/regression.txt) records seven directed suites and one subsystem UVM suite. Timing values come from simulation. APB functional coverage applies only to defined bins. [Structural coverage](../../results/coverage_summary.txt) reports statements, branches, conditions and tool-recognized FSMs by file. Missing categories do not imply closure.
- [Formal](../../results/formal_summary.txt) covers two and three stages of reset, input synchronization and filtering, plus 8-bit synchronous FIFOs of depths 4 and 16. [Mutation](../../results/mutation_summary.txt) detected all 14 selected mutations within ten steps. Both checks target common blocks.
- [FSM netlist injection](../../results/fsm_netlist.txt) checks 36, 36, 25, 4, 144 and 49 source-code/bit-position combinations for UART TX, UART RX, SPI master, SPI slave, I2C master and I2C slave respectively. All 294 trials check idle recovery, `STATUS[23]` and W1C. Non-idle source codes are forced while other datapath registers retain idle context.
- [Synthesis](../../results/hardware_metrics.csv) records OOC resource and timing estimates for six tops. XDC/OOC review also uses the locally generated `*.check.rpt`, `*.exceptions.rpt` and `methodology.rpt`. Board timing and metastability are outside this scope.

## Common platform

| ID | Implementation | Test or review |
|---|---|---|
| REQ-COM-001 | `do254_rst_sync`, `serial_apb_regs`, `serial_subsys_apb_top` | `tb_bus_timing`, `formal` |
| REQ-COM-002 | `do254_sync_ff`, `serial_ip_timing.xdc` | `formal`, `XDC/OOC` |
| REQ-COM-003 | `do254_glitch_filter` | `tb_i2c`, `formal` |
| REQ-COM-004 | `do254_sync_fifo` | `formal`, `mutation`, `serial_uvm_tb` |
| REQ-COM-005 | `serial_apb_regs`, `serial_subsys_apb_top` | `tb_bus_timing`, `serial_uvm_tb`, `OOC` |
| REQ-COM-006 | `serial_apb_regs`, `protocol cores` | `tb_uart`, `tb_spi`, `tb_i2c`, `tb_uart_spi_limits` |
| REQ-COM-007 | `uart_tx`, `uart_rx`, `spi_*_core`, `i2c_*_core` | `tb_uart`, `tb_spi`, `tb_i2c`, `FSM` |

## UART

| ID | Implementation | Test or review |
|---|---|---|
| REQ-UART-001 | `uart_baud_gen` | `tb_uart`, `lint` |
| REQ-UART-002 | `uart_tx` | `tb_uart` |
| REQ-UART-003 | `uart_rx` | `tb_uart` |
| REQ-UART-004 | `uart_rx` | `tb_uart` |
| REQ-UART-005 | `uart_core` | `tb_uart`, `serial_uvm_tb` |
| REQ-UART-006 | `uart_core` | `tb_uart`, `tb_uart_spi_limits` |
| REQ-UART-007 | `uart_core` | `tb_uart_spi_limits` |
| REQ-UART-008 | `uart_core` | `tb_uart`, `review` |
| REQ-UART-009 | `uart_tx`, `uart_rx` | `tb_uart`, `FSM` |
| REQ-UART-010 | `uart_apb_top`, `serial_apb_regs` | `tb_uart_spi_limits`, `serial_uvm_tb` |
| REQ-UART-011 | `uart_core`, `uart_tx`, `uart_rx` | `tb_uart_spi_limits`, `tb_serial_edges` |

## SPI master

| ID | Implementation | Test or review |
|---|---|---|
| REQ-SPIM-001 | `spi_master_core` | `tb_spi` |
| REQ-SPIM-002 | `spi_master_core` | `tb_bus_timing`, `tb_uart_spi_limits` |
| REQ-SPIM-003 | `spi_master_core` | `tb_spi`, `review` |
| REQ-SPIM-004 | `spi_master_core` | `tb_uart_spi_limits`, `tb_serial_edges` |
| REQ-SPIM-005 | `spi_master_core` | `tb_spi`, `tb_uart_spi_limits`, `bus_edges_tb`, [FPGA](../../demo/measurements/bus_comparison.csv) |
| REQ-SPIM-006 | `spi_master_core` | `tb_spi`, `serial_uvm_tb` |
| REQ-SPIM-007 | `spi_master_core` | `tb_spi`, `tb_bus_timing` |
| REQ-SPIM-008 | `spi_master_core` | `tb_spi`, `FSM` |
| REQ-SPIM-009 | `spi_master_apb_top`, `serial_apb_regs` | `tb_spi`, `tb_uart_spi_limits`, `serial_uvm_tb` |
| REQ-SPIM-010 | `spi_master_core`, `spi_master_apb_top` | `tb_uart_spi_limits` |

## SPI slave

| ID | Implementation | Test or review |
|---|---|---|
| REQ-SPIS-001 | `spi_slave_core` | `tb_spi`, `XDC/OOC` |
| REQ-SPIS-002 | `spi_slave_core` | `tb_spi`, `serial_uvm_tb` |
| REQ-SPIS-003 | `spi_slave_core` | `tb_uart_spi_limits`, `tb_spi` |
| REQ-SPIS-004 | `spi_slave_core` | `tb_spi` |
| REQ-SPIS-005 | `spi_slave_core` | `tb_spi` |
| REQ-SPIS-006 | `spi_slave_core` | `tb_spi`, `FSM` |
| REQ-SPIS-007 | `spi_slave_core`, `spi_slave_apb_top` | `tb_uart_spi_limits` |

## I2C master

| ID | Implementation | Test or review |
|---|---|---|
| REQ-I2CM-001 | `i2c_master_core` | `tb_i2c`, `OOC` |
| REQ-I2CM-002 | `i2c_master_core` | `tb_i2c`, `formal` |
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
| REQ-I2CM-013 | `i2c_master_apb_top`, `i2c_master_core` | `tb_i2c_recovery`, `tb_bus_timing`, `review` |

## I2C slave

| ID | Implementation | Test or review |
|---|---|---|
| REQ-I2CS-001 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CS-002 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb` |
| REQ-I2CS-003 | `i2c_slave_core` | `tb_i2c`, `serial_uvm_tb`, `review` |
| REQ-I2CS-004 | `i2c_slave_core` | `tb_i2c`, `tb_serial_edges` |
| REQ-I2CS-005 | `i2c_slave_core` | `review` |
| REQ-I2CS-006 | `i2c_slave_core` | `tb_i2c`, `FSM` |
