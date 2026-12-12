# SPI and I²C boundary simulations

> **Pre-fix archive**　This page describes the earlier RTL. The current version passes [all 36 directed probes](../../demo/measurements/probes.json), which are included in the [328 UVM and FPGA boundary cases](../../demo/rev4/README.md).

[中文](README_CN.md) · [Source hashes and results](../../demo/measurements/previous_probes.json) · [I²C log](../../demo/measurements/i2c_probe.txt) · [SPI log](../../demo/measurements/spi_probe.txt)

On 2026-12-12, Icarus Verilog 12.0 ran 36 directed scenarios at 50 MHz through public ports. These digital tests use no forced internal states and no physical devices. They are separate from the 2448 SPI and 123 I²C matrix cases.

## Two concurrent I²C readers

The [bench](tb_i2c_read_arbitration.sv) connects two copies of the controller and one target on an ideal open-drain bus. Both controllers start simultaneously using the same clock and divider. Each case runs at DIV 124, 30 and 12, nominally 100, 400 and 1000 kHz. All addresses use seven bits.

| kind | Scenario | Observed at all three settings |
|---|---|---|
| 0 | Both read one byte at 0x52 | First byte A5, one STOP, no flags |
| 1 | A reads 0x53, B reads 0x52 | A reports address arbitration loss with flags 02, B receives A5 |
| 2 | Both read 0x52, A requests one byte, B requests two | **A misses arbitration loss. B receives A5 7F from a target loaded with A5 FF. All flags are 00 and the bus shows two STOPs** |
| 3 | Both read two bytes at 0x52 | B receives A5 FF, one STOP, no flags |

In kind 2 the 18th SCL rising edge clocks the first data byte's ACK. A releases SDA for NACK, B holds SDA low for ACK and the target releases SDA. The bus reads low. At the 19th rising edge A drives SDA low and B receives a zero as the next byte's most significant bit. Log field release18 lists target, B and A in that order with 1 for release. The second field defaults to 00 when fewer than two bytes are available.

REQ-I2CM-008 requires the controller to release both lines and flag arbitration loss. The requirement does not enumerate read ACK conflicts. The RTL checks arbitration in ST_TX_BIT and omits this check in ST_RX_ACK. The probe rejects missing loss indication, interference with B, incorrect B data or an extra STOP. A single-controller EEPROM read cannot exercise this conflict.

## Changing SPI polarity across frames

The [bench](tb_spi_cpol.sv) uses the APB controller with DIV 5 and 8-bit words 55 and AA. CS is released between words. Each group sweeps initial polarity, phase and whether the second frame selects the same or a different target. All frames contain 16 clock edges strictly inside the asserted CS interval.

| kind | Scenario | System clocks from last SCLK transition to second CS assertion |
|---|---|---|
| 0 | Queued, polarity unchanged | 13 or 19 in all eight cases |
| 1 | Queued, polarity changed during first frame | **Zero in all eight. SCLK assumes the new polarity in the same cycle as CS assertion** |
| 2 | Reconfigure when idle, then queue second word | Three in all eight |

REQ-SPIM-001, 002 and 005 address static modes, clock generation and target selection. No minimum lead time is stated for dynamic polarity changes. The simultaneous transition warrants a compatibility check with the selected device. This probe establishes no external sampling failure. Drain the queue, wait for idle and allow the target's required setup interval when changing polarity.

## Reproduction

Run from tb/edge_review. Elsewhere, supply `--ip` with the project directory containing rtl. Output defaults to results. Use a separate output directory to retain the original observations.

```powershell
python -B run_edge_review.py --output results_repeat
```

The script returns 2 for failed read arbitration checks. Add `--strict-spi` to reject a simultaneous CPOL and CS transition as well. The recorded RTL returned 2. Compilation errors, control failures or missing cases abort the run.
