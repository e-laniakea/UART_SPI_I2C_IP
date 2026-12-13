# UART_SPI_I2C_IP · Interface timing

[Home](../README.md) · [中文](TIMING_DIAGRAMS_CN.md) · [Architecture](do254/HDD_ARCHITECTURE.md) · [Regression](../results/regression.txt)

APB addresses are peripheral offsets. Add the subsystem base (UART 000, SPI master 100, SPI slave 200, I²C master 300, slave 400). Serial fields are conceptual, not scaled to `clk`. M/S mean master/slave. Open drain: `oe_n=0` pulls low, `1` releases; the bus rises only when all drivers release.

**Reading the figures.** In cycle traces, Cn is the value sampled at rising edge n, before register updates. The first cell starts at the leftmost tick. A change caused by Cn appears at Cn+1. Illustrations compress time; do not infer electrical limits. X means ignored or unspecified, Z means high impedance. Payloads and addresses are hexadecimal; counters are decimal.

`err_status`, `err_clr_p`, `os_cnt` and `rxd_sync` are internal probes, not pins. S / Sr / P denote START, repeated START and STOP. A / N mean ACK and NACK. The SDA owner is responsible for the slot but releases the line for a 1.

## Index

- [APB-01 · Write then read](#apb-01)
- [APB-02 · Read and error response](#apb-02)
- [APB-03 · Empty read and W1C](#apb-03)
- [UART-01 · UART transmit / 8N1](#uart-01)
- [UART-02 · Three-sample vote](#uart-02)
- [UART-03 · Parity and two stops](#uart-03)
- [UART-04 · Rejected receive frames](#uart-04)
- [SPI-01 · SPI mode 0 / full duplex](#spi-01)
- [SPI-02 · SPI mode 1 / full duplex](#spi-02)
- [SPI-03 · SPI mode 2 / full duplex](#spi-03)
- [SPI-04 · SPI mode 3 / full duplex](#spi-04)
- [SPI-05 · Continuous burst and release](#spi-05)
- [I2C-01 · START, data and STOP](#i2c-01)
- [I2C-02 · Write one byte](#i2c-02)
- [I2C-03 · Register read / repeated START](#i2c-03)
- [I2C-04 · Clock stretching](#i2c-04)
- [I2C-05 · Fault signatures](#i2c-05)

## APB-01

**Write then read** · Cycle trace · [WaveJSON](timing/src/apb-01.json) · [SVG](timing/svg/apb-01.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-01 · Write then read](timing/svg/apb-01.svg)

C5 sets up CFG; C6 commits 00030001. Keep PSEL high and lower PENABLE at C7 to start the read. The next access returns the new value at C8.

## APB-02

**Read and error response** · Cycle trace · [WaveJSON](timing/src/apb-02.json) · [SVG](timing/svg/apb-02.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-02 · Read and error response](timing/svg/apb-02.svg)

Read CFG at C8. Offset 30 is unmapped; sample PSLVERR at C10, not in setup. Ignore PRDATA for an error response. C11 begins a write.

## APB-03

**Empty read and W1C** · Cycle trace · [WaveJSON](timing/src/apb-03.json) · [SVG](timing/svg/apb-03.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-03 · Empty read and W1C](timing/svg/apb-03.svg)

Enable error IRQ with 80 at offset 14. Empty RX_DATA returns zero at C14. Underflow sets bit 5 at C16. Writing 20 to ERR_CLR at C18 produces a registered clear at C19; IRQ is low at C20.

## UART-01

**UART transmit / 8N1** · Illustration / selected events · [WaveJSON](timing/src/uart-01.json) · [SVG](timing/svg/uart-01.svg)

`TX_DATA=0xA5 · 8N1 · LSB first`

![UART-01 · UART transmit / 8N1](timing/svg/uart-01.svg)

Each column is one bit time, not one clk. Start drives low. The eight data bits are sent least significant first. Stop and idle are both high. A TX FIFO write queues a word; it is not the start edge.

## UART-02

**Three-sample vote** · Illustration / selected events · [WaveJSON](timing/src/uart-02.json) · [SVG](timing/svg/uart-02.svg)

`uart_rx · ST_DATA · 16×`

![UART-02 · Three-sample vote](timing/svg/uart-02.svg)

Columns are tick_16x events. The synchronized line briefly dips at 7. Samples at 6, 7 and 8 vote 1; the data state shifts that result at 15. The stop check is earlier, at 8.

## UART-03

**Parity and two stops** · Illustration / selected events · [WaveJSON](timing/src/uart-03.json) · [SVG](timing/svg/uart-03.svg)

`TX_DATA=0x37 · 7E2 / 7O2`

![UART-03 · Parity and two stops](timing/svg/uart-03.svg)

37 has five set bits. Even parity appends 1; odd appends 0. Two transmitted stops do not imply strict RX checking: set both CFG[31] and CFG[20] for that.

## UART-04

**Rejected receive frames** · Illustration / selected events · [WaveJSON](timing/src/uart-04.json) · [SVG](timing/svg/uart-04.svg)

`uart_rx · 8E1 · independent examples`

![UART-04 · Rejected receive frames](timing/svg/uart-04.svg)

Three separate frames, each starting with clear status. A bad parity bit prevents enqueue. A low first stop sets frame error. An all-zero frame held low also sets break; wait for the line to return high.

## SPI-01

**SPI mode 0 / full duplex** · Illustration / selected events · [WaveJSON](timing/src/spi-01.json) · [SVG](timing/svg/spi-01.svg)

`CPOL=0 · CPHA=0 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-01 · SPI mode 0 / full duplex](timing/svg/spi-01.svg)

Sample on rising edges; shift on falling edges. D7 must already be valid at the first leading edge.

## SPI-02

**SPI mode 1 / full duplex** · Illustration / selected events · [WaveJSON](timing/src/spi-02.json) · [SVG](timing/svg/spi-02.svg)

`CPOL=0 · CPHA=1 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-02 · SPI mode 1 / full duplex](timing/svg/spi-02.svg)

Sample on falling edges; shift on rising edges. Launch D7 on the first leading edge.

## SPI-03

**SPI mode 2 / full duplex** · Illustration / selected events · [WaveJSON](timing/src/spi-03.json) · [SVG](timing/svg/spi-03.svg)

`CPOL=1 · CPHA=0 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-03 · SPI mode 2 / full duplex](timing/svg/spi-03.svg)

Sample on falling edges; shift on rising edges. D7 must already be valid at the first leading edge.

## SPI-04

**SPI mode 3 / full duplex** · Illustration / selected events · [WaveJSON](timing/src/spi-04.json) · [SVG](timing/svg/spi-04.svg)

`CPOL=1 · CPHA=1 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-04 · SPI mode 3 / full duplex](timing/svg/spi-04.svg)

Sample on rising edges; shift on falling edges. Launch D7 on the first leading edge.

## SPI-05

**Continuous burst and release** · Illustration / selected events · [WaveJSON](timing/src/spi-05.json) · [SVG](timing/svg/spi-05.svg)

`cs_hold=1 · mode 0 · 8 bit`

![SPI-05 · Continuous burst and release](timing/svg/spi-05.svg)

Preload both FIFOs. CS stays low across the byte boundary. Drive the pad only when spi_miso_oe_n is low; raw CS rising releases it immediately. Z describes the external pad, not spi_miso_o.

## I2C-01

**START, data and STOP** · Illustration / selected events · [WaveJSON](timing/src/i2c-01.json) · [SVG](timing/svg/i2c-01.svg)

`open drain · first bit = 1`

![I2C-01 · START, data and STOP](timing/svg/i2c-01.svg)

SDA falls while SCL is high for START. The master first pulls SCL low, holds SDA, then releases it for D7. Intervening bits are omitted. A rising SDA with high SCL is STOP.

## I2C-02

**Write one byte** · Illustration / selected events · [WaveJSON](timing/src/i2c-02.json) · [SVG](timing/svg/i2c-02.svg)

`address 0x52 · TX_DATA: 05A4 → 0C3C`

![I2C-02 · Write one byte](timing/svg/i2c-02.svg)

A4 is the seven-bit address 52 shifted left with R/W=0. On each ninth clock the master releases SDA; a slave pulls it low for ACK. The second command includes STOP.

## I2C-03

**Register read / repeated START** · Illustration / selected events · [WaveJSON](timing/src/i2c-03.json) · [SVG](timing/svg/i2c-03.svg)

`address 0x52 · register 0x20 · data 0xD1`

![I2C-03 · Register read / repeated START](timing/svg/i2c-03.svg)

Queue 05A4, 0420, 05A5 and 1A00. Sr changes direction without STOP. The slave supplies D1. The master releases SDA on the ninth clock (NACK), then issues STOP. Read D1 from RX_DATA once available.

## I2C-04

**Clock stretching** · Illustration / selected events · [WaveJSON](timing/src/i2c-04.json) · [SVG](timing/svg/i2c-04.svg)

`stretch_en=1 · waiting for slave TX data`

![I2C-04 · Clock stretching](timing/svg/i2c-04.svg)

The master releases SCL but the slave still holds it low. A TX write supplies the missing word. The physical clock can rise only after both release it. Configure TIMEOUT to bound waiting.

## I2C-05

**Fault signatures** · Illustration / selected events · [WaveJSON](timing/src/i2c-05.json) · [SVG](timing/svg/i2c-05.svg)

`I2C master · independent cases · TIMEOUT > 0`

![I2C-05 · Fault signatures](timing/svg/i2c-05.svg)

Independent status snapshots: no ACK with stop_on_nack=1, a transmitted 1 overridden by a peer, and SCL held low past the watchdog. After arbitration loss let the peer finish. Clear flags with W1C; clearing a flag cannot force an external pin high.

## Editing and rendering

Open any [source](timing/src/) in WaveDrom Editor. Save strict JSON (no comments). For consistent white backgrounds and standalone SVG files, run the following from the repository root. Requires Python 3.9+, a trusted Windows WaveDrom Editor 3.5.0 executable with bundled JavaScript, and Chrome or Edge. Set `WAVEDROM_BROWSER` for a custom browser path. No npm install required.

```powershell
.\scripts\render_timing.ps1 -Editor 'C:\Tools\WaveDrom\wavedrom-editor.exe'
```

Replace the example path with your local executable. Commit both JSON and SVG. Rendering updates the drawings only; it does not run RTL simulations or update the prose.
