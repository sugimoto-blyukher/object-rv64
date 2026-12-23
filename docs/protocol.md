# UART management protocol v1

The physical link uses 8N1. The FPGA build selects 1,000,000 or 115,200 baud. The virtual 16550's divisor and line settings do not change the physical link.

COBS encodes each frame, followed by a zero octet. The decoded frame holds a six-byte little-endian header, up to 1,024 payload bytes, and a four-byte little-endian CRC-32/ISO-HDLC checksum over the header and payload. Header fields are version `u8`, opcode `u8`, sequence `u16`, and payload length `u16`. Version is 1. The host sends one request at a time. Sequence 65535 identifies asynchronous events. Retry a timeout with the same sequence and identical bytes. The FPGA compares the complete previous request and replays its serialized reply. A different request with the same sequence returns error 7. Undecodable frames and frames with invalid CRC or version are discarded.

| Opcode | Request | Data in an ACK |
|---|---|---|
| 01 PING | Empty | Empty |
| 02 INFO | Empty | Clock in Hz `u32`, TCM bytes `u32`, DDR bytes `u32`, state `u8`, DDR ready `u8` |
| 03 RESET_HOLD | Empty | Empty |
| 04 WRITE_MEM | Physical address `u64`, 0 to 1,016 bytes | Empty |
| 05 READ_MEM | Physical address `u64`, length 0 to 1,023 `u16` | Requested bytes |
| 06 RUN | Physical entry `u64`, physical DTB address `u64` | Empty |
| 07 HALT | Empty | Empty |
| 08 STATUS | Empty | State `u8`, reason `u8`, PC `u64` |
| 09 PERF | Empty | Five counters in the order below |
| 0A CONSOLE_IN | Raw bytes | Empty, or error 5 if the entire payload does not fit |
| 0B RESUME | Empty | Empty |

ACK opcode 80 prefixes its payload with the request opcode. NACK opcode 81 carries the request opcode and one error byte. Error codes are 1 malformed, 2 range or failed memory operation, 3 wrong CPU state, 4 unsupported, 5 busy, 6 DDR not ready, and 7 sequence conflict. States are 0 reset-held, 1 running, 2 halted, and 3 fault. The current RTL returns reason zero and implements states 0–2. A HALT timeout forces reset and returns the reset-held state in a subsequent STATUS. The timeout is one tenth of a second after HALT starts. The host can write TCM or DDR only when the CPU has stopped. The range beginning at `0x20000000` contains the `tcm_size` bytes reported by INFO. It is 128 KiB in the standalone profile and 32 KiB in the combined DDR profiles. Any successful nonempty host write while halted forbids RESUME.

| Event | Payload |
|---|---|
| 90 CONSOLE_OUT | Raw bytes drained from the virtual UART TX FIFO |
| 91 RESULT | Exit code `u32`, followed by the five counters |
| 92 FAULT | Reserved for fatal diagnostics |

PERF and RESULT counter order is cycles, retired instructions, conditional branches, taken conditional branches, and architectural traps. Each is a little-endian `u64`. RESULT captures the counters after the exit-store retires and before queuing the event on the physical UART. Code 0 indicates a successful bare-metal test. RTL also exposes these counters at PMU offsets 0x08 through 0x28. A store at PMU offset zero generates RESULT.

On a graceful HALT, the core stops at an instruction boundary. The DDR profile writes back dirty data before acknowledging the halt. On RESET_HOLD, already accepted transfers drain before host ownership. A forced reset can discard dirty cache data. Board power-on resets the UART controller and DDR. Host RESET_HOLD resets the CPU and its translation state. The command preserves UART configuration, FIFOs, and the DDR controller.
