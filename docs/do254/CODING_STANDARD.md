# RTL coding rules

[中文版](CODING_STANDARD_CN.md) · [Verification plan](HVP_VERIFICATION_PLAN.md) · [Traceability](HRVM_TRACEABILITY.md)

| ID | Rule | Review point |
|---|---|---|
| RULE-01 | Use `clk` for sequential protocol logic. Generate baud and bus timing with clock enables and counters. | Treat slave clock pins as sampled data. Inspect OOC clock reports. |
| RULE-02 | Assert reset asynchronously and synchronize release once per shared domain. | The subsystem bypasses local bridges. Standalone wrappers enable their bridge by default. Stall selected APB accesses until released. |
| RULE-03 | Apply `ASYNC_REG` and `SHREG_EXTRACT=NO` to input synchronizers. | Scope input exceptions to the first stage. Keep later stages and internal loopback timed. Raw SPI slave CS may disable MISO asynchronously. |
| RULE-04 | Filter synchronized I2C pins using registered consensus. Use a three-sample majority for UART. | Review consensus latency and sampling tests. Sampling does not establish analog noise margins. |
| RULE-05 | Default combinational outputs and provide complete decoding. Use `serial_apb_regs` for shared CSR behavior. | Inspect lint and latch reports, reserved-bit masks, transfer completion and simultaneous error clear/set. |
| RULE-06 | Use explicit one-hot encodings and illegal-state recovery in all six protocol FSMs. Preserve the state flops with `fsm_encoding="none"`, `keep` and `dont_touch`. | Check the RTL codebook, retained cells and forced single-bit faults in the [functional netlist](../../results/fsm_netlist.txt). |
| RULE-07 | Keep bidirectional buffers at the board boundary. | I2C outputs drive low or release. SPI slave MISO data and enable remain separate. |

Review these rules with the source and generated reports for the same revision. A passing test covers its documented scope only.
