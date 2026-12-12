# Hardware requirements (HRD)

## Additional checks, 2026-12-12

**UART-RX-START** · `uart_rx` rejects a false start after two high votes at count 7 or 8 and accepts a subsequent falling edge. Check payload, depth, flags and counters.

**I2C-M-SYNC** · `i2c_master_core` samples at the end of the shared high phase and follows a joint repeated START. The losing controller releases SCL/SDA without an extra STOP. Exercise address, payload and read-response arbitration.

See [UVM stimuli](../../tb/rev4/traces.sv) and [reproduction and evidence](../../demo/rev4/README.md). Ports and register definitions are unchanged.

[中文版](HRD_REQUIREMENTS_CN.md) · [Design and registers](HDD_ARCHITECTURE.md) · [Traceability](HRVM_TRACEABILITY.md)

The matrix maps each retained requirement ID to implementation, tests and review scope. Additional IDs cover UART disable, SPI timeouts, I2C command validation and explicit recovery. These engineering requirements do not establish airworthiness certification.

## Common platform

| ID | Requirement |
|---|---|
| REQ-COM-001 | Synchronize reset release by default. Share one bridge inside the subsystem. With bypass selected, the caller supplies synchronous release. |
| REQ-COM-002 | Synchronize asynchronous serial data and control inputs with at least two ASYNC_REG stages before sequential protocol processing. Keep internal loopback paths timed. |
| REQ-COM-003 | Reject short I2C spikes by requiring consecutive equal samples and registering the consensus. |
| REQ-COM-004 | Provide single-clock FWFT queues with count, full and empty flags, thresholds, flush priority and rejected-access pulses. Honor pre-edge full and empty on concurrent requests. |
| REQ-COM-005 | Provide offsets `0x00..0x2C` in five APB3 slots. Stall a selected device during local reset and commit only a ready access. Allow zero-wait transfers after reset, signal invalid words or slots and avoid latches. |
| REQ-COM-006 | Expose sticky errors at `STATUS[23:16]`. Clear individual flags with low-byte W1C at `0x10`. Preserve simultaneous new events. |
| REQ-COM-007 | Use six explicit one-hot protocol FSMs. When the illegal-state branch executes, return to idle and flag `STATUS[23]`. |

## UART

| ID | Requirement |
|---|---|
| REQ-UART-001 | Generate a 16× clock enable using a 16-bit integer and an optional 8-bit fraction. Preserve integer division for F=0 and use no derived clock. |
| REQ-UART-002 | Transmit 5–8 data bits, optional even or odd parity and one or two stop bits. Idle TXD high. |
| REQ-UART-003 | Use three mid-bit samples at 16× oversampling. Reject starts with a high majority. |
| REQ-UART-004 | Report parity, framing and break errors. Wait for high after a low first stop. In optional strict two-stop mode, discard a frame missing the second stop, flag a framing error and retain a candidate next start. |
| REQ-UART-005 | Buffer a 16-byte back-to-back burst with default 16-entry TX and RX FIFOs. |
| REQ-UART-006 | Select internal TXD loopback after the external synchronizer with `CTRL[3]`. |
| REQ-UART-007 | Count consecutive enabled, nonempty RX idle cycles. Raise `STATUS[22]` and raw IRQ bit 6 at a nonzero timeout threshold. |
| REQ-UART-008 | Provide 16-bit saturating parity and frame error counters, cleared by `CTRL[4]`. |
| REQ-UART-009 | Report TX or RX illegal-state recovery through the UART FSM error bit. |
| REQ-UART-010 | Mask FIFO, timeout and error interrupts with `IRQ_EN` and expose raw and masked status. |
| REQ-UART-011 | Capture frame format per frame. On disable, finish the current transmission, keep queued bytes and stop receiving. |

## SPI master

| ID | Requirement |
|---|---|
| REQ-SPIM-001 | Support all four CPOL/CPHA combinations. |
| REQ-SPIM-002 | Register SCLK. For external MISO use at least `SYNC_STAGES + 1` clocks per half-cycle. Preserve the programmed divider in loopback. |
| REQ-SPIM-003 | Support 8, 16 and 32-bit configurations and either bit order. |
| REQ-SPIM-004 | Support one to eight CS outputs. Out-of-range selection shall retain the word, release all targets and flag `STATUS[22]`. |
| REQ-SPIM-005 | Support held-CS bursts for the same target. Release CS before changing targets. After a change of polarity, stabilize SCLK at least one system clock before asserting a new CS. |
| REQ-SPIM-006 | Buffer TX and RX, report overflow or underflow and count RX overflow. |
| REQ-SPIM-007 | Route MOSI internally to RX when `CTRL[3]` is set. |
| REQ-SPIM-008 | Release CS and signal the FSM error on illegal-state recovery. |
| REQ-SPIM-009 | Provide maskable FIFO, idle and error interrupts. |
| REQ-SPIM-010 | With APB timeout enabled, limit the entire CS assertion. On expiry release CS, set `STATUS[21]` and discard incomplete RX data. |

## SPI slave

| ID | Requirement |
|---|---|
| REQ-SPIS-001 | Detect synchronized CS and SCLK edges on `clk` and sample synchronized MOSI. |
| REQ-SPIS-002 | Support all four modes and both bit orders. |
| REQ-SPIS-003 | Drive MISO only during an active enabled selection. Raw CS high must disable the output promptly. |
| REQ-SPIS-004 | Send idle fill on empty TX and flag and count underrun. |
| REQ-SPIS-005 | Flag a mid-word deselection in `STATUS[20]` and discard the incomplete word. |
| REQ-SPIS-006 | Return to idle and signal the FSM error on illegal-state recovery. |
| REQ-SPIS-007 | On enabled CS timeout release MISO, set `STATUS[21]` and require deselection before rearming. |

## I2C master

| ID | Requirement |
|---|---|
| REQ-I2CM-001 | Use split open-drain inputs, constant-low data outputs and active-low enables. |
| REQ-I2CM-002 | Use two synchronizer stages and three consensus samples by default on SCL and SDA. |
| REQ-I2CM-003 | At 50 MHz with default filters and ideal lines, provide nominal 100 kHz, 400 kHz and 1 MHz presets. |
| REQ-I2CM-004 | Execute queued START, WRITE, READ with ACK/NACK and STOP commands. |
| REQ-I2CM-005 | Support repeated START between write and read operations without releasing the transaction. |
| REQ-I2CM-006 | Wait for observed SCL high during clock stretching. |
| REQ-I2CM-007 | Flag and count NACK. When configured, issue STOP and discard queued continuations of the failed transfer. |
| REQ-I2CM-008 | On arbitration loss release both lines and flag the event. Include a NACK overridden by a peer ACK in the read response bit. Do not issue STOP on loss. |
| REQ-I2CM-009 | Bound blocked waits with a nonzero timeout. Count one missing-command timeout even if the cleanup STOP also stalls. |
| REQ-I2CM-010 | Track external transactions and defer the initial START while another controller owns the bus. |
| REQ-I2CM-011 | Release the open-drain lines and signal the FSM error on illegal-state recovery. |
| REQ-I2CM-012 | Flag malformed or orphan commands in `STATUS[19]`. Disable shall release both lines, including during stretch. |
| REQ-I2CM-013 | Allow explicit clear with `TX_DATA=0x2000` or gated `CTRL[6]`. Refuse clocking when SCL is low or a peer owns the bus. Attempt at most nine recovery clocks and generate STOP if SDA releases. |

## I2C slave

| ID | Requirement |
|---|---|
| REQ-I2CS-001 | Detect START, repeated START and STOP on synchronized, filtered inputs. |
| REQ-I2CS-002 | Match and acknowledge the programmed 7-bit address. |
| REQ-I2CS-003 | Buffer multi-byte reads and writes across repeated START. ACK a received data byte only if accepted into the RX FIFO. |
| REQ-I2CS-004 | Optionally stretch SCL when TX is empty and establish the first data bit before releasing SCL. |
| REQ-I2CS-005 | On stretch timeout release both lines and flag timeout and TX underrun. |
| REQ-I2CS-006 | Release the open-drain lines and signal the FSM error on illegal-state recovery. |
