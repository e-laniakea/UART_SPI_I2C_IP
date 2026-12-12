# UART, SPI and I²C simulation results

## Current revision

[Simulation records](../../results/bus_matrix) · [UART measurements](../../demo/measurements/comparison.csv) · [Directed APB tests](../uart_fractional/README.md)

All 2811 original UVM combinations are retained. The UART 240 exercise integer-mode compatibility. The rate experiment now uses fractional division and strict stop checking. It passed 504 nominal configurations and 1800 phases. Another 384 phases check paired dividers against nominal peers and against 750000 and 1500000. The current runner publishes to `results/uvm_fractional`. The older CSV and text below are retained for comparison.

## Archived integer-divider results

[中文](README_CN.md) · [Simulation records](../../results/bus_matrix) · [Board summary](../../demo/measurements/groups.csv) · [Source checksums](../../results/bus_matrix/sources.csv)

On 2026-12-12, ModelSim SE-64 10.5 with UVM 1.2 ran seven existing directed benches, one existing subsystem UVM test, three new protocol UVM tests and a separate UART characterization bench at 50 MHz. These are digital simulations. The production RTL, existing benches and hardware results remain unchanged.

## Scope of the original evidence

The [subsystem sequence](../uvm/serial_uvm_pkg.sv) exercised UART 8N1 at DIV 1 with pin loopback, SPI mode 3 with 8-bit MSB-first words, CS0 and DIV 5, and I²C with target 0x3A, prescale 12 and a two-byte write followed by a repeated START and two-byte read. The scoreboard checked five ID reads, one unmapped access and 18 data transfers. Its 100% refers to APB slots, reads/writes, three IRQ categories and the slot-by-direction cross, excluding unmapped writes.

The directed benches additionally checked selected frame formats, SPI modes and bit orders at 8 bits, three I²C clock profiles and fault recovery. Those results did not establish the full combinations below.

## New UVM tests

Each test has a sequence, driver, scoreboard and covergroups. Each row requires a successful check. The runner checks the exact ID set and measured fields independently, then verifies five cross counts in the UCDB reports. All 2811 declared combinations passed with zero UVM errors or fatals. One combination can include several frames, words or error injections.

| Test | Dimensions | Hit / planned | Evidence |
|---|---|---:|---|
| [UART](uart_matrix.sv) | 5–8 bits × none/even/odd × 1/2 stops × 10 rates | 240/240 | [CSV](../../results/bus_matrix/uart.csv) · [bins](../../demo/measurements/uart_bins.txt) |
| [SPI master](spi_matrix.sv) | 8/16/32 bits × modes 0–3 × MSB/LSB × DIV 0/1/2/3/5/11 × CS0–7 × held/separate | 2304/2304 | [CSV](../../results/bus_matrix/spi.csv) · [bins](../../demo/measurements/spi_bins.txt) |
| SPI slave | Same widths, modes, bit orders and frame policies × external equivalents of DIV 3/5/11, one CS | 144/144 | log |
| [I²C transfers](i2c_matrix.sv) | 100/400/1000 kHz × 0x08/0x3A/0x77 × 1/2/8/16 bytes × write/read/repeated START | 108/108 | [CSV](../../results/bus_matrix/i2c.csv) · [bins](../../demo/measurements/i2c_bins.txt) |
| I²C recovery | Three speeds × address NACK, clock stretching, arbitration loss, bus clear and command starvation at target 0x52 | 15/15 | log |

### UART

The UVM peer drives RX at 9600, 19200, 38400, 57600, 115200, 230400, 460800, 781250, 1562500 and 3125000 baud. TX edges, decoded data, frame and stop durations are checked against the integer-divider contract. The bench checks 480 TX frames, 720 normal and recovery RX frames, 160 parity faults and 240 first-stop faults including error counts, write-one-to-clear and recovery. Another 384 frames use ±2% skew at 115200, 781250, 1562500 and 3125000.

**The second stop bit applies to TX only.** [uart_core](../../rtl/uart/uart_core.v) passes `stop_bits` to TX. [RX](../../rtl/uart/uart_rx.v) returns to idle after checking one stop bit. At 115200 baud, 8N2 configuration accepted all eight consecutive 8N1 frames with zero framing errors. Strict enforcement would need an explicit RX policy. There is no 1.5-stop, mark or space parity setting.

### Independent nominal-rate characterization

The [additional SystemVerilog bench](uart_rate_probe.sv) exercises the UART core with loopback off and the closest integer divisor under `50,000,000 / (16 × (DIV + 1))`. The first pin pulse measures TX bit width. The peer drives RX at nominal speed. The TX observer knows each frame boundary and samples at the nominal bit centers, an optimistic receiver assumption. Each phase uses eight back-to-back frames each way, with hex 55, AA, 00, FF, 7F, 80, C3 and 3C masked to the selected width. At 1200, 2400 and 4800 baud we sampled one phase, and four phases at each other rate. This yields 1800 trials and 14400 frames per direction.

**456 of 504 combinations matched in this sample. The other 48 showed errors.** Each affected rate had errors in every format. These 504 combinations overlap the UVM matrix and are accounted for separately. After a missing byte, positional mismatches can include downstream shifts. Error fields may overlap and cannot be added to compute a bit error rate.

| Requested baud | Measured baud | Error | Observation |
|---:|---:|---:|---|
| 115200 | 115740.741 | +0.4694% | All formats matched |
| 230400 / 460800 | 223214.286 / 446428.571 | −3.1188% | All matched, verify peer tolerance |
| 921600 | 1041666.667 | +13.0281% | All formats affected, 8N1 received 16/32 with 16 framing errors |
| 1000000 / 1500000 / 3000000 | 1041666.667 / 1562500 / 3125000 | +4.1667% | All matched with limited clock margin |
| 2000000 | 1562500 | −21.8750% | All formats affected, 8N1 received 16/32 with 8 framing errors |

[All formats](../../results/bus_matrix/uart_rates.csv) · [Phase detail](../../results/bus_matrix/uart_phases.csv) · Pin log · [Chart](../../results/bus_matrix/uart_compatibility.png)

### SPI and I²C

Independent SPI peers and a passive pin monitor check both directions, sampling edges, CS timing, slave output enable and FIFOs for two full-duplex words. With two synchronizer stages, master DIV 0, 1 and 2 all give a three-cycle half-period. The other half-periods are 4, 6 and 12 clocks. In-word rates are approximately 8.333, 6.250, 4.167 and 2.083 MHz. Slave mode uses the latter three, and its CSV div field describes the external clock. Held CS permits an inter-word gap.

I²C connects the IP master and slave. A passive open-drain monitor decodes data, ACK/NACK, START, repeated START and STOP. RS writes two bytes and reads the indicated length. Measured periods are 500, 125 and 50 clocks with 250, 65 and 25 low clocks respectively. Stretch durations are 530, 155 and 80 clocks. Each clock is 20 ns. The clear test checks nine pulses while SDA stays low and then a retry. Each exceptional scenario includes a recovery write of 0x96 without reset. Byte and boundary counts include recovery. Timing is taken from the recovery transfer and err retains the diagnostic status. CSV addresses are decimal.

## Reproduction and limits

Run from the IP root with Python 3.10, Matplotlib, ModelSim 10.5, UVM 1.2 and a compatible 64-bit GCC.

```powershell
python -B -X utf8 scripts/run_uvm_matrix.py
```

A new work library is created under `build/uvm_matrix` for each run. Only a completed run updates `results/uvm_fractional`. The runner rejects missing or duplicate IDs, UVM errors, partial crosses and surviving fault controls. Add `--strict-rates` to exit with code 2 after report publication for any nominal-rate mismatch. The original `scripts/run_sim.ps1` retains the eight-suite baseline.

- Isolated RTL copies force a single stop on TX, force MSB-first on SPI master, and extend I²C low timing by two clocks. The monitors detected 120 UART errors, 2304 SPI data errors and a 502-cycle I²C period instead of 500. These are diagnostic message counts.
- Merged source coverage covers the eight original benches and three new UVM tests. Statements reached 833/875, branches 492/519, conditions 86.1%, extracted states 26/26 and transitions 42/59. ModelSim did not extract an I²C master FSM. See the file breakdown and [transition details](../../results/fsm_netlist.txt). The existing tb_bus_timing and tb_serial_edges benches produced 12 and 10 unconnected-port warnings respectively. All added benches ran without warnings.
- The remaining transition bins include UART RX disable during data or parity, SPI master timeout in CS setup and I²C slave stretch timeout. Some reset and inferred paths require a reachability review. No exclusions were applied.
- Coverage is limited to the stated clocks, formats, dividers, addresses, traffic, depths and fault scenarios. It does not establish analog rise times, physical clock tolerance, metastability behavior or board interoperability.
