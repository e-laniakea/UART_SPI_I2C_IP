# Serial IP revision 4 measurements

See the [case data](../measurements/comparison.csv) and [image digests](../measurements/images.csv). Use the [standalone runner](../STANDALONE.md) to generate fresh images and capture your own packet logs before replay.

Use `python -B demo/rev4/check_baseline.py` to reproduce both archived failures in a temporary workspace and verify byte-exact CSVs.

2026-12-12 · XC7A35T-FGG484-2 · 50 MHz · Vivado 2022.2 · ModelSim 10.5 / UVM 1.2 · [中文](README_CN.md)

## Changes and evidence

UART rejects a false start once two high votes are available at oversampling count 7 or 8. A two-cycle spike 324 clocks before a real start previously changed `55` to `D5` or lost `FF`. Both bytes now arrive correctly. The 360 cases combine five divider settings with 8N1, 8N2, 7E1 and 8O2, spike width, offset and consecutive frames. [258 baseline failures](../../results/rev4/uart_old/cases.csv) fell to zero.

I²C follows the filtered end of the shared high phase and joint repeated START. Ten divider pairs exercise both winners, address, payload, read responses and tied reads. The tests check release, error codes, slave data, extra clocks and STOP. [78 baseline failures](../../results/rev4/mix_old/cases.csv) fell to zero. External ports, registers and SPI functionality are unchanged.

## Cycle and rate checks

| IP | UVM | 35T | WNS / WHS (ns) | Image manifest & comparison |
|---|---|---|---|---|
| UART | [360](../../results/rev4/uart/cases.csv) | 3 × 2,035,746 | +5.558 / +0.085 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |
| I²C | [100](../../results/rev4/mix/cases.csv) | 3 × 520,476 | +4.086 / +0.077 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |
| UART RATE | [2,186](../../results/bus_matrix/) | 2,186 | +3.039 / +0.081 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |

All three normal trials in each trace suite returned zero mismatches. One additional trial flipped one expected bit per case. The comparators detected all 360 and 100 injected mismatches. The FPGA checks the UVM port traces in fabric. The rate suite covers 1,800 baud/phase cases, 192 matched peers, 192 offset peers and two stop modes. The peer runs in fabric. COM8 carries control packets at 115200 and does not establish PC compatibility at every target rate.

[Detailed bus comparison](../measurements/bus_comparison.csv) covers 240 UART, 2,728 SPI and 171 I²C cases, consisting of 2,811 matrix and 328 boundary cases. Additional checks cover 20 subsystem cases, eight Flash divider settings, 12 EEPROM speed/length cases and three read-only 8,192-byte windows. All windows at 100, 400 and 1,000 kHz have CRC32 `A2973F38` in this run. The current-address EEPROM start can vary between runs. Multi-controller arbitration, glitches and fault injection use on-chip stimuli. External electrical margins remain outside this evidence.

[Six OOC implementations](../../results/hardware_metrics.csv) target xc7a35tcpg236-1 at 100 MHz. The subsystem uses 2,397 LUTs and 1,353 FFs with +2.353/+0.130 ns setup/hold slack. [Netlist simulation](../../results/fsm_netlist.txt) recovered from 294 single-bit flips. Merged coverage for the eight base benches is 852/911 statements, 499/536 branches, 26/26 states and 41/60 transitions.

## Reproduction

Use the [local runner](../STANDALONE.md) with `uart`, `mix` or `rate`. Run `python -B scripts/run_bus_matrix.py` and `python -B scripts/run_bus_edges.py` for the broader simulation suites. The published serial runner covers three of the nine measured images.
