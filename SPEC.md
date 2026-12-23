# Arty S7-50 RV64 Linux SoC — Codex Implementation Specification

## 0. Mission

Implement an original, hardware-executable RV64 CPU and complete SoC on Digilent Arty S7-50. Optimize single-thread integer execution time, not advertised IPC or feature count. Final deliverable: boot real RV64 Linux on the FPGA and operate its BusyBox shell from a PC through the board's USB-UART. Do not substitute an existing CPU core. Reuse licensed DDR PHY/controller, standard IP, OpenSBI, Linux and Buildroot where useful.

Work in the existing repository. Inspect actual tools, board revision, constraints and existing code before choosing implementation details. Prefer Veryl, with synthesizable SystemVerilog/Verilog for unsupported features/IP interfaces; Yosys/OpenXC7, Verilator, Spike and openFPGALoader. Use Vivado as a documented fallback/comparison if the OSS DDR path is blocked and it is available. Do not require proprietary tools for simulation. Do not install system-wide dependencies or flash an unidentified device. Pin dependencies and provide reproducible commands. Implement and test, not just propose a design. Keep passing milestones working; fix regressions before continuing. Never invent test, synthesis, timing, benchmark or physical-board results. If hardware/tools are unavailable, produce runnable scripts, report the exact blocker, and distinguish simulated, placed/routed, and physically verified results.

Priority: (1) correctness, (2) PC-controlled Linux boot/recovery, (3) measured performance. Retain a single-issue profile; promote dual issue only if measured execution time improves. No external add-on hardware, FPGA-to-PC emulation, Linux GUI, network, storage filesystem persistence, SMP, F/D/V or out-of-order scheduling required.

## 1. Hardware and targets

Device: XC7S50-1CSGA324 (-1), 32,600 LUT, 65,200 FF, 75 RAMB36, 120 DSP48E1; board: 100 MHz oscillator, 256 MiB x16 DDR3L, USB-UART/JTAG. Validate exact schematic/revision and pin constraints. Soft whole-SoC budgets: 25k LUT, 45k FF, 64 RAMB36, 32 DSP; hard limit is device capacity. Target timing closure at 100 MHz, optimize toward 125 MHz; 150 MHz is exploratory. If lower frequency is necessary for functional bring-up, report it; a timing-violating bitstream is not a performance result. All figures are targets, not measured claims.

Prove DDR initialization, calibration, address/data integrity and sufficient sustained bandwidth early. Use a known compatible DDR controller/PHY (prefer LiteDRAM/OpenXC7; see board demos), not a new PHY from scratch. Independent DDR clock/reset/calibration; explicit CDC for controller/CPU clocks. CPU reset must not reset DDR or UART controller. If calibration requires firmware, boot a small TCM/ROM initializer then halt it before host loads DDR. Gate DDR accesses on successful calibration and report errors/timeouts.

## 2. CPU

- RV64IMAC_Zicsr_Zifencei_Zicntr; little endian, LP64 soft-float, one hart, 32 x 64-bit GPR (x0=0), M/S/U modes, Sv39. No unsupported extensions in misa/DTB/toolchain flags. Implement RV64 W-instruction sign-extension and full M/A semantics (including LR/SC, AMO.W/D, reservation invalidation, aq/rl and fences). Aligned data accesses; trap misalignment according to ISA. Optional Zba/Zbb/Zbs only after base verification.
- M/S CSR, traps/delegation, MRET/SRET, WFI, ECALL/EBREAK, mstatus/sstatus, mtvec/stvec, epc/cause/tval, mip/mie/sip/sie, satp, sfence.vma, mcounteren/scounteren, cycle/time/instret and IDs. Implement legal WARL behavior and privilege checks, precise interrupt/exception priorities, SUM/MXR/MPRV, and a spec-compliant PMP configuration (target 8 entries, protect resident M-mode firmware). Timer/SSIP/STIP must work with OpenSBI. Validate required CSR/access behavior against privileged spec and the selected Linux/OpenSBI versions.
- Baseline: single-issue in-order. Final candidate: asymmetric in-order dual-issue, up to 2 ordered retire/cycle. F0 PC/predict -> F1 synchronous fetch -> D align/decompress/decode -> I RF/issue -> X execute -> M response -> W retire. Parameterize issue width; change stage boundaries only for measured benefit. 64b fetch, 16B+ align buffer, C boundary crossing and 8–16 instruction queue. All stages carry valid/kill; tag pending fetches to discard stale responses.
- Lane A: 64-bit ALU, branch/AGU, MUL/DIV and LSU; lane B: simple 64-bit ALU. Shared 32x64 RF, logical 4R/2W; start FF + mux/forwarding, compare LUTRAM/LVT if timing/area limits. Both ALUs target one-cycle add/sub/logic/compare/shift. FPGA DSP for pipelined MUL/MULH/MULHSU/MULHU and MULW; iterative DIV/REM incl. W variants, divide-by-zero and signed overflow. Initial long operations may stall the backend. One LSU, 8/16/32/64-bit byte-enable accesses.
- Pair oldest lane A with younger simple ALU; reject same-pair RAW/WAW (ignore x0), unresolved hazards and structural conflicts. Forward newest older result on every source. No younger issue behind an older control-transfer; serialize CSR, DIV, A, fences, MMIO and exception-sensitive ops initially. Later allow flexible lane assignment and late ALU if measured improvement. Preserve age order and precise exceptions; younger instructions never commit after an older trap. Stores/MMIO side effects only once and only when safe to retire. No speculative device accesses.
- Predictor: static baseline, then 256-entry tagged BTB, 1k x 2-bit gshare (10-bit GHR), 16-entry RAS. Update on commit initially; any speculative history/RAS requires recovery. Redirect kills all younger state. Compare predictor/RF/issue alternatives under identical workload and clock settings.

## 3. Memory system

- Bare/debug profile: 128 KiB unified TCM, 64-bit dual-port BRAM (32 RAMB36 nominal), 8 KiB boot ROM, no external RAM dependency. Linux profile: same TCM for bootstrap/diagnostics plus 256 MiB DDR3. 8 KiB 2-way I$ and 8 KiB 2-way D$, 32B lines, physical tags; write-back/write-allocate D$. Blocking refill/eviction first; add small store buffer/prefetch only after correctness and measurement. Coherent single-hart path: page walker uses current physical data including dirty PTEs; serialize A/D update and permission checks. Host memory access only after CPU stops and ownership transfers; invalidate caches before fresh RUN, flush dirty lines on graceful HALT. Forced reset may discard uncommitted/dirty state (document this). No host writes to live CPU memory.
- Sv39: canonical virtual address check, 3-level page walker, 4 KiB/2 MiB/1 GiB leaf handling, PTE validity/reserved/alignment checks, U/S/R/W/X, SUM/MXR/MPRV, A/D hardware update, faults with correct cause/tval. Start fully associative 8-entry ITLB + 8-entry DTLB (evaluate 16 entries); ASID=0 WARL acceptable; full local TLB flush for SFENCE.VMA. PMP checks on physical accesses and PTW; reject addresses beyond mapped physical space. Ensure SFENCE.VMA orders page-table updates and invalidates affected translations; FENCE.I ensures prior writes become visible to instruction fetch and kills stale fetch/lines. Test page walks, permissions, huge pages, cross-page instructions, faults, dirty PTE and ASID/WARL behavior.
- Simple ready/valid interconnect, request address/data/mask/size, response data/error. Uncached, strongly ordered MMIO. Route atomics and PTW through one coherent physical memory path. No combinational giant crossbar on critical TCM path. Document bus ownership and CDC/reset.

| Physical range | Device |
|---|---|
| 0x00010000–0x00011fff | 8 KiB boot/diagnostic ROM |
| 0x02000000–0x0200ffff | CLINT-compatible mtime/mtimecmp/MSIP (hart 0) |
| 0x0c000000–0x0fffffff | PLIC-compatible interrupt controller (UART source 1, M/S contexts) |
| 0x10000000–0x10000fff | NS16550A-compatible virtual UART; reg-shift=2, reg-io-width=4 |
| 0x10001000–0x10001fff | Boot parameter registers / GPIO |
| 0x10002000–0x10002fff | PMU / bare-metal exit / diagnostics |
| 0x20000000–0x2001ffff | 128 KiB RWX TCM |
| 0x80000000–0x8fffffff | 256 MiB DDR3 RWX |

Unmapped physical accesses fault. Implement standard CLINT register offsets and PLIC priority/pending/enable/threshold/claim/complete with one external source and correct target contexts; specify timer tick rate in DTB. Implement 16550 registers (DLAB/divisor, IER/IIR/FCR, LCR, MCR, LSR, MSR, SCR, RX/TX FIFOs and IRQ) as needed by unmodified Linux 8250 driver and OpenSBI; distinguish its virtual UART register semantics from physical transport baud. Use real TX/RX FIFO flow control, no fake ready bits.

## 4. PC interface (mandatory)

Physical USB-UART 8N1, 1 Mbaud target, 115200 compatibility build; actual baud/overrun test. USB-JTAG programs FPGA. A hardware controller (not CPU firmware) owns UART framing, reset/halt, boot params, TCM/DDR host port and console FIFOs. It stays responsive on CPU hang. The CPU's virtual 16550 connects to framed console events; PC decodes them, so Linux console and management share one USB cable. No reliance on an external debugger or special peripherals.

Protocol v1: COBS(header || payload || CRC32) + 0x00. LE header: version:u8=1, opcode:u8, seq:u16, length:u16. Payload <=1024 bytes; CRC-32/ISO-HDLC over header+payload, u32 LE. Validate length, CRC, protocol, physical range, state before side effects. One outstanding host request; cache last request/response for exact retry (reject same-seq different request); seq=0xffff for async events. ACK=0x80: request opcode:u8 + response data; NACK=0x81: request opcode:u8 + error:u8. Define error enum 1 malformed, 2 range, 3 state, 4 unsupported, 5 busy, 6 DDR-not-ready, 7 seq-conflict. Bad undecodable frames may be discarded. Do not interleave frame bytes.

| Op | Request and action |
|---|---|
| 01 PING | empty; ACK |
| 02 INFO | empty; ACK actual clock_hz:u32, tcm_size:u32, ddr_size:u32, status:u8, ddr_ready:u8 |
| 03 RESET_HOLD | empty; force CPU reset, stop/abort/drain outstanding bus traffic safely, invalidate caches, grant host ownership; keep UART/DDR alive |
| 04 WRITE_MEM | addr:u64 + <=1016 data bytes; only stopped and calibrated for DDR; range check |
| 05 READ_MEM | addr:u64 + len:u16 (<=1023); only stopped; ACK read bytes |
| 06 RUN | entry:u64 + dtb_addr:u64; only RESET_HELD; aligned valid entry; set boot params, release at ROM stub |
| 07 HALT | drain older ops at instruction boundary, flush dirty D$, save architectural PC, stop CPU, grant host ownership; timeout -> RESET_HOLD |
| 08 STATUS | ACK state:u8 (0 reset-held, 1 running, 2 halted, 3 fault), reason:u8, pc:u64 |
| 09 PERF | ACK ordered LE u64 counters; define field order and event semantics in protocol.md |
| 0A CONSOLE_IN | raw bytes -> UART RX FIFO; BUSY if no space; no duplicate injection |
| 0B RESUME | resume from graceful HALT, only if memory untouched, invalidated frontend/TLB state as required |
| 90 CONSOLE_OUT | async raw TX bytes |
| 91 RESULT | async bare-metal exit_code:u32 and counter snapshot |
| 92 FAULT | async diagnostic PC/cause/tval, never treat normal Linux-managed exceptions as fatal |

Hardware FSM arbitration invariants: host never owns TCM/DDR during CPU requests or pending cache refill, and CPU cannot start with host pending traffic. RESET_HOLD must work even during WFI, trapped CPU or console backpressure. Pause/resume requires no host memory modifications; after writes, reset+RUN is mandatory. Snapshot counters coherently. Boot ROM loads entry/DTB pointer from host parameter registers, sets a0=0 and a1=DTB address, satp=0, then jumps to entry in M-mode. Include a ROM diagnostic path.

## 5. Linux boot and SDK

Build a minimal pinned mainline RV64 Linux (S-mode, Sv39, UP, 8250 serial, CLINT/SBI timer, PLIC, initramfs; disable FPU and all unsupported ISA/features), OpenSBI generic FW_JUMP (custom platform hooks only if truly necessary), Buildroot BusyBox rootfs built for **RV64IMAC/LP64 soft-float**. Do not accidentally use LP64D userspace or RV64GC binaries. Verify actual compile flags/ELF attributes and configure firmware, DTB, kernel consistently. Use static initramfs for first boot; no SD card/U-Boot/network dependency.

Boot layout (check sizes and reject overlap):
- OpenSBI firmware: DDR 0x80000000, reserve 0x80000000–0x801fffff in DTB.
- Linux Image (uncompressed, embedded initramfs): DDR 0x80200000, 2 MiB aligned. Configure FW_JUMP_ADDR accordingly.
- DTB: DDR 0x88000000, non-overlapping, valid memory range. Set hart=0, ISA/privilege/MMU, timebase-frequency, 256 MiB RAM node, reserved firmware, CLINT, PLIC and ns16550a with clock/interrupt/stride, chosen stdout-path and `console=ttyS0,115200 earlycon` (validate actual driver/DTB settings). OpenSBI -> kernel: a0=hartid, a1=physical DTB pointer, satp=0, S-mode.

Python 3 host CLI/library (pyserial, pyelftools), configurable port and baud. `load` validates ELF64 LE RISC-V PT_LOAD bounds, writes bytes and zero-fills p_memsz-p_filesz, verifies readback; no executable relocation unsupported by loader. `boot-linux` holds reset, checks DDR readiness, uploads firmware/Image/DTB with progress + CRC/retry/readback, then RUN firmware entry with DTB argument. `console` is interactive framed terminal (raw keystrokes, decoded stdout). Report elapsed upload/boot separately from CPU benchmark; UART transport is slow, so keep image minimal. Provide bare-metal crt0/linker/hello/echo/benchmark; build scripts/configs for Linux artifacts, all version-pinned.

Proposed commands implement, not merely document:
```
make check-tools
make sim PROFILE=single
make test
make bitstream PROFILE=linux-single FREQ_MHZ=100
make linux-images
make flash BOARD=arty-s7-50
socctl --port PORT info
socctl --port PORT load build/hello.elf
socctl --port PORT run
socctl --port PORT boot-linux --sbi fw_jump.bin --kernel Image --dtb board.dtb
socctl --port PORT console
socctl --port PORT halt
socctl --port PORT perf --json
socctl --port PORT bench build/coremark.elf --repeat 5
```

## 6. Milestones and acceptance gates

0. **Board bring-up**: clocks/reset, UART FSM + host CLI, ROM/TCM, SRAM read/write + CRC/retry, independent reset/halt. DDR-only build: prove calibration, walking bits, address aliasing, burst/random across banks and full mapped capacity on actual board. If blocked, continue TCM sim/RTL but do not declare Linux-capable hardware.
1. **RV64 single issue**: RV64I then M/C/Zicsr/Zifencei/Zicntr; hello+echo+exit from host-loaded ELF; Spike commit differential (correct word/64-bit arithmetic, compressed boundaries, traps). Implement PMU + baseline microbenchmarks.
2. **Linux architecture**: A, S/U, CSR/delegation, Sv39/PTW/TLB, PMP, CLINT/PLIC/16550, DDR caches. Differential/arch tests plus directed virtual memory/atomic/interrupt/cache tests; boot OpenSBI, Linux and BusyBox in simulation if feasible. Do not proceed to dual issue until correctness tests pass.
3. **Linux on FPGA**: actual timing-closed bitstream, upload images, reach interactive shell; `uname -m` => riscv64, `/proc/cpuinfo`, `free`, echo, fork/exec, file creation in tmpfs, page allocation/mmap/protection tests, timer sleep, console input/interrupt. Verify repeated cold boot and recovery from hang. Record real board logs. Simulation/QEMU output alone is not acceptance.
4. **Performance**: add dual issue, forwarding, predictor, compare against same RTL single issue and optional established core reference. Optimize RF/issue/memory timing; retain configurable single issue. Run regressions including precise dual retire/exception/flush/store and Linux boot. If dual issue fails timing or loses runtime, keep single issue as final measured winner; report both.
5. **Release**: deterministic builds, host CLI, SDK, DTS, boot image configs, simulation/reference/board tests, measured reports; repeat bare-metal boot 100x and Linux boot at least 5x when board available. Deliver original RTL; verify PC can recover stuck CPU without reprogramming fabric.

Tests: Verilator unit/integration; Spike ordered commit comparison incl. rd, PC, instruction, trap, memory mask/address/data, privilege; architecture tests matching advertised extensions; assertions for x0, age order, speculative side effects, MMIO, atomics, TLB/PTW, dirty eviction, cache maintenance, FIFO and host ownership. Save seeds and failing traces. Use a debug trace profile (RVFI-like 1/2 lanes, optional capture); measure performance profile separately. Never silently skip failures: report unsupported test scope and missing dependencies.

## 7. Optimization and measurement

Primary metric: geometric mean of Embench-IoT runtime where benchmarks fit; secondary CoreMark/s (official CRC and >=10s), Linux boot time, Linux userspace integer workloads, dependent/independent ALU, load-use, branch, memcpy, DDR bandwidth and cache misses. Measure actual elapsed cycles via mcycle/minstret plus clock rate (IPC, throughput), counter snapshots, 5 repetitions, median/dispersion, separate UART transfer time. PMU: cycles/retired, single/dual issue, RAW/fetch/load-use stalls, branch/miss, I$/D$/TLB misses, LS/mul/div busy, traps. Run identical compiler flags, binary, memory and workload for comparisons. Compare single vs dual, predictor off/on, FF vs LUTRAM RF, 8/16 KiB caches if resources permit, P&R seeds and clock constraints. Store LUT/FF/BRAM/DSP, timing slack and real frequency. No false-path/multicycle exception without a genuine documented reason. Target sustained 2 IPC on independent ALU pairs; no guarantee on real code. Reject incorrect or timing-violating configurations. Choose fastest verified configuration, not largest feature set.

Suggested tree: `rtl/{core,soc,host,board}`, `firmware/{boot,crt0,drivers}`, `os/{dts,configs,scripts}`, `host/`, `verification/`, `profiles/`, `results/`, `docs/`. Keep README quickstart and a short STATUS.md with phase, exact build/test commands, failures and next action. Keep generated/vendor files isolated. Include licenses and pinned revisions.

References for implementation (not evidence of this design being verified):
- Board features/manual: https://digilent.com/shop/arty-s7-spartan-7-fpga-development-board/ ; https://digilent.com/reference/_media/reference/programmable-logic/arty-s7/arty-s7_rm.pdf
- OpenXC7 board DDR demos and physical checks: https://github.com/openXC7/demo-projects (ddr3-test-arty-s7, litex-ddr-arty-s7)
- ISA specs: https://docs.riscv.org/reference/isa/ ; Spike: https://github.com/riscv-software-src/riscv-isa-sim
- Comparison design only: https://github.com/SpinalHDL/VexiiRiscv
- Linux RISC-V boot ABI: https://docs.kernel.org/next/riscv/boot.html
- OpenSBI requirements: https://github.com/riscv-software-src/opensbi/blob/master/docs/platform_requirements.md ; generic platform: https://github.com/riscv-software-src/opensbi/blob/master/docs/platform/generic.md
- Buildroot: https://github.com/buildroot/buildroot ; CoreMark: https://github.com/eembc/coremark ; Embench: https://github.com/embench/embench-iot
