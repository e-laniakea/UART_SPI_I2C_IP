# Hardware verification plan (HVP)

## Additional checks, 2026-12-12

**UART-RX-START** · `uart_rx` rejects a false start after two high votes at count 7 or 8 and accepts a subsequent falling edge. Check payload, depth, flags and counters.

**I2C-M-SYNC** · `i2c_master_core` samples at the end of the shared high phase and follows a joint repeated START. The losing controller releases SCL/SDA without an extra STOP. Exercise address, payload and read-response arbitration.

See [UVM stimuli](../../tb/rev4/traces.sv) and [reproduction and evidence](../../demo/rev4/README.md). Ports and register definitions are unchanged.

[中文版](HVP_VERIFICATION_PLAN_CN.md) · [Traceability](HRVM_TRACEABILITY.md) · [Coding rules](CODING_STANDARD.md)

## Run order and acceptance

Run from the IP root. Retain results with the source revision that produced them. Rerun after changing RTL or constraints.

1. `.\scripts\check_cleanroom.ps1` checks source conventions and compiles the subsystem using Icarus Verilog 2005 with warnings enabled.
2. `.\scripts\run_sim.ps1` runs ModelSim unit tests and UVM 1.2. Require the expected success banner for each suite, no APB assertion failures and zero UVM errors or fatals. Review [regression](../../results/regression.txt) and merged [structural coverage](../../results/coverage_summary.txt) independently. The APB coverage collector measures defined slot and access bins only.
3. `python scripts/run_formal.py` and `python scripts/run_mutation.py` use Yosys SAT. Use native Yosys or install `yowasp-yosys` with Python. Require induction success on all controls and a reachable failure within ten sampled steps for each mutant. A compiler failure or timeout fails the run.
4. `.\scripts\run_synth.ps1` runs Vivado OOC for five standalone wrappers and the subsystem, then the functional netlist fault test and resource analysis. Review latches, slack and timing exceptions. The Artix-7 `xc7a35tcpg236-1` synthesis target uses a 10 ns clock. The [estimates](../../results/hardware_metrics.csv) exclude implementation and board timing.

## Simulation suites

| Suite | Checks |
|---|---|
| `tb_uart` | Frame formats, burst, bit period, baud mismatch, loopback, false starts, parity, frame, break and illegal-state recovery |
| `tb_spi` | Four modes, bit order, CS hold, loopback, underrun, mid-word abort and illegal-state recovery |
| `tb_i2c` | Addressing, repeated START, stretching, glitches, NACK, arbitration, queue cleanup, timeout and illegal-state recovery |
| `tb_uart_spi_limits` | Disable during TX, queued resume, 16-cycle RX idle timeout, CS count and index combinations, target change, CS timeouts, slave rearm and MISO release |
| `tb_serial_edges` | Eight CS pins, enable with flush, external SPI loop, UART disable, missing I2C command and stretch release |
| `tb_bus_timing` | First APB write after reset, SPI pin versus internal loopback, I2C timing, CTRL clear pulse and flush priority |
| `tb_i2c_recovery` | Digital periods, malformed commands, blocked STOP, nine-pulse limit, retry, protection of peer traffic and disable |
| `serial_uvm_tb` | APB transfers across five slots, invalid slot response, scoreboard and interrupt behavior |

## Limits of the evidence

- [Formal](../../results/formal_summary.txt) assumes reset at the first sample only. Subsequent inputs and resets are arbitrary. The single-clock `async2sync` model checks release latency, synchronized data, filter consensus and FIFO ordering, thresholds, flags and flush. The FIFO proof watches an arbitrary stable address. [Mutation](../../results/mutation_summary.txt) changes one RTL expression at a time in temporary copies.
- RTL tests force zero-hot state. `scripts/check_fsm.py` inspects the retained one-hot cells, then runs the Vivado functional netlist with UNISIM and Icarus. For each source code it flips one Q bit, checks return to idle and reads and clears `STATUS[23]` over APB. The [trials](../../results/fsm_netlist.txt) exercise decoding with the remaining datapath idle. They do not replay every protocol history.
- Check `build/synth_reports/` for `*.check.rpt`, `*.exceptions.rpt` and `methodology.rpt`. Confirm that only external asynchronous inputs to the first stage and external reset to bridge clear pins receive the intended exceptions. Review the direct SPI slave output-disable path separately. Physical CDC reliability, pad timing, board delays, pull-ups and I2C rise times require system-specific analysis.

## Additional SPI and I²C verification

Run the matrix, boundary UVM and FPGA replay using the [reproduction guide](../../demo/rev4/README.md). Require complete unique IDs, matching matrix fields and matching trace lengths with zero differences on three boundary passes. Expect one detection per injected case and failures in all 11 selected legacy controls. Report physical read tests separately.
