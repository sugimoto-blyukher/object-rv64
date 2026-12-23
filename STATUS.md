# Implementation and verification status

The original RV64 SoC passed the bare-metal gate on the XC7S50 at a **12 MHz CPU clock and 115200 baud**. The separate DDR-only image also passed physical calibration and memory probes at 1 Mbaud. The combined Linux FPGA boot gate remains open.

| Milestone | Actual result |
|---|---|
| Tool and board identification | Read-only JTAG detected XC7S50 IDCODE 0x0362f093. The Digilent FTDI UART is exposed as `/dev/ttyUSB1` in this workspace. The PCB revision remains unconfirmed. |
| Physical UART | 1,024 paced 8N1 round trips at 1 Mbaud. The physical 115200-baud TCM run also passed maximum-size framed transfers, CRC rejection, and exact replay. [1 Mbaud log](results/uart-loopback.txt), [TCM log](results/tcm-board.txt) |
| Physical TCM and recovery | Read/write probes across 128 KiB, host-loaded hello and echo, five ALU runs, HALT/RESUME, and RESET_HOLD from WFI passed. 100 independent CPU reset, upload/readback, RUN and RESULT repetitions passed in 9.695 seconds on the later seed-2 image. [Latest board log](results/tcm-latest-board.txt), [repeat log](results/tcm-latest-repeat-boots.txt) |
| RV64IMAC differential | Spike matched 945 ordered commits and 161 memory transactions for seed `0x56434`, including W operations, multiply/divide corners, serialized atomics and a split compressed-fetch boundary. The comparison checks PC, instruction, privilege, register value, memory address, lane mask and store value. |
| Privileged and peripheral simulation | Sv39 three page sizes, A/D updates, SFENCE.VMA, SUM, PMP priority, S-mode page faults, a split-page instruction fault, U-mode ECALL, CLINT machine software/timer interrupts, UART interrupt via PLIC, and delegated SSIP passed. |
| DDR simulation | Delayed memory model passed walking bits, 90 address probes spanning 256 MiB and an 8 KiB transfer. Dirty eviction, FENCE.I, graceful writeback and resume passed. |
| Physical DDR | The upstream smoke image returned no UART response. The framed DDR-only image calibrated and passed walking bits, 90 address probes spanning the 256 MiB map, and the 8 KiB transfer in 6.748 seconds. [Upstream probe](results/ddr-demo-uart.txt), [framed DDR board log](results/ddr-framed-board.txt) |
| Linux images and boot | The DTS compiled and OpenSBI 1.6 FW_JUMP built with verified RV64IMAC/LP64 ELF attributes. OpenSBI completed FW_JUMP into an S-mode probe that verified hart ID, DTB address, satp, the SBI BASE ECALL, and a supervisor interrupt from the SBI TIME ECALL on the original RTL. Linux 6.12.10 linked as an LP64 Image and reached its early 8250 console on the original RTL. The freestanding Linux PID 1 probe passed again after the 32 KiB TCM and cache tag changes. The Buildroot SDK completed after resuming the existing build directory. The static BusyBox image is ready. The physical Linux shell remains open. [OpenSBI timer transcript](results/opensbi-timer-simulation.txt), [kernel compiler flags](results/linux-probe-compiler-flags.txt), [Linux probe transcript](results/linux-probe-simulation.txt) |
| Performance and release | Retained the single-issue profile. Dual issue, dynamic branch prediction, the wider PMU, and application benchmark coverage remain open. |

## Measured implementation results

| Profile and environment | Result |
|---|---:|
| Single issue, no fetch-word reuse, Verilator, median of five | 16,084 cycles |
| Single issue with reuse, Verilator, median of five | 14,074 cycles |
| Single issue with reuse, physical at 12 MHz, median of five on the earlier result-snapshot revision | 14,073 cycles |
| Single issue with reuse, physical at 12 MHz, later seed-2 image | 14,074 cycles |
| 100 MHz registered-writeback comparison, OpenXC7 seed 1 | 40.35 MHz estimated maximum, timing failed |
| 100 MHz TCM target, OpenXC7 seed 1 | 51.79 MHz estimated maximum, −9.31 ns setup slack |
| 12 MHz TCM target, OpenXC7 static placement seeds 1 and 2 | 45.61 and 44.96 MHz estimated maximum, both passed |
| DDR diagnostic with 12 MHz management, seed 1 | 73.80 MHz management maximum and 97.77 MHz controller maximum against 12 and 83.33 MHz |
| Combined Linux profile with 12 MHz CPU, seed 1 | 37.52 MHz CPU maximum and 74.05 MHz DDR-controller maximum against 12 and 83.33 MHz |

The simulated cycle counts had zero observed dispersion across five runs per variant. Fetch reuse cut the simulated cycle count by 2,010 cycles, or 12.5%, on the same ALU ELF. The registered-writeback candidate passed the cycle test with the same count and failed the 100 MHz route. The 100 MHz failing route was never used on the board. [100 MHz report](results/tcm-100mhz-timing.json), [12 MHz report](results/tcm-12mhz-timing.json)

## Commands and blockers

- Run the verification targets with `PYTHONPATH=build/python make test`. The physical TCM run used `PLACER=static make bitstream PROFILE=single FREQ_MHZ=12 BAUD=115200` and the matching `make flash` command.
- The full-profile 100 MHz attempt hit an internal Yosys FSM-extraction assertion in `consteval.h`. The fallback profile keeps that CPU controller FSM in its RTL encoding. The independent 12 MHz host variant passed timing and physical probes. The first combined 12 MHz design failed the DDR timing constraint and reported 33,830 packed LUT sites. The uncached fallback passed direct DDR loads and stores, FENCE.I, HALT, and RESUME in simulation. [DDR-only timing](results/ddr-framed-timing.json), [first combined timing](results/linux-12mhz-seed1-timing.json)
- The Linux SDK resumes the existing Buildroot output and retains the pinned host m4 C17 workaround. The completed build includes the cross-GCC toolchain, musl, BusyBox and the CPIO used by the SDK kernel.
- The current host protocol reserves fatal FAULT events and publishes five performance counters. Full 16550 compatibility, full architecture-suite coverage and full-capacity DDR stress remain acceptance items.


## Combined 12 MHz resource audit

| Profile | Yosys LUT1–LUT6 | Packed LUT sites | FFs | RAMB36E1 | RAMB18E1 |
|---|---:|---:|---:|---:|---:|
| Baseline, 32-bit PMP | 21,127 | 30,199 | 8,743 | 36 | 3 |
| 32 KiB TCM and synchronous tags | 21,084 | 29,981 | 8,736 | 12 | 7 |
| 32 KiB TCM, synchronous tags and frame RAM | 20,384 | 28,533 | 8,719 | 12 | 9 |
| Experimental DDR calibration byte index | 19,689 | 27,839 | 8,693 | 12 | 9 |

The baseline allocated 32 RAMB36E1 blocks to TCM and four to L1 data. I-cache tags used 24 RAM64M cells, D-cache tags used 32 RAM128X1S cells, and the host receive and reply buffers used another 192 RAM64M cells. The revised build allocates eight RAMB36E1 blocks to TCM, two to each L1 data cache, two RAMB18E1 blocks to each L1 tag array, and five RAMB18E1 blocks to the host packet storage. The standalone TCM remains 128 KiB. The hierarchical audit reports shared logic separately because the implementation netlists are flattened. [Yosys before audit](results/linux-bram-before-yosys.txt), [Yosys after audit](results/linux-bram-after-yosys.txt), [per-block resource audit](results/linux-bram-hierarchy-audit.txt)

| Routed build | CPU at 12 MHz | DDR controller at 83.33 MHz |
|---|---:|---:|
| Baseline seed 3 | 35.73 MHz, pass | 77.33 MHz, fail |
| 32 KiB TCM and cache tags, seed 4 | 42.75 MHz, pass | 71.18 MHz, fail |
| Same netlist, experimental nextpnr timing placement seed 5 | Aborted before routing | Aborted on a nextpnr relptr bounds assertion |
| 32 KiB TCM, cache tags and frame RAM, static seed 6 | 43.55 MHz setup, two hold violations | 72.42 MHz, fail |
| Same netlist, timing-weighted heap placement seed 7 | No routed result | Stopped after two placement iterations took 892 seconds |
| Same static seed 6 placement with timing-driven ripup | No final timing report | Stopped after 226 routing iterations with persistent timing failures |
| Experimental DDR calibration byte index, static seed 9 | 44.55 MHz setup, one hold violation | 75.67 MHz, fail |

The seed 6 DDR estimate was 91.99 MHz before routing. Its final DDR path took 13.81 ns, including 11.21 ns of routing. The two CPU-domain hold violations were each 0.05 ns at the D-cache tag RAM input. The DDR byte-index experiment removed unreachable bit shifts. A SAT check proved equivalence of the offset update, lane data, mask and training pattern comparison for all reachable byte offsets. The final seed 9 DDR path took 13.22 ns. Its remaining hold repair could not place a buffer near the tag RAM input. The byte-index change remains an experiment. Its two DDR-only routes reached 82.73 and 81.39 MHz, below the 83.33 MHz target. [Baseline seed 3 report](results/linux-12mhz-seed3-before-timing.json), [seed 4 report](results/linux-bram-seed4-timing.json), [seed 6 summary](results/linux-bram-seed6-timing.txt), [seed 9 report](results/linux-bram-byte-index-timing.json), [byte-index proof](results/linux-ddr-byte-index-proof.txt), [DDR-only seed 1](results/ddr-byte-index-standalone-seed1.json), [DDR-only seed 2](results/ddr-byte-index-standalone-seed2.json)

The resumed SDK produced a 939,008-byte Buildroot CPIO, a 136,120-byte OpenSBI image and a 1,649-byte board DTB. Both gzip builds timed out at `inflate_fast`. The rebuilt SDK embeds the same CPIO uncompressed and produces a 2,830,848-byte Linux Image. Its firmware, kernel and DTB are byte-identical to the image set that reached the BusyBox root shell in simulation. The kernel build used `-mabi=lp64` and `-march=rv64imac_zicsr_zifencei`. BusyBox 1.37.0 is static and soft-float. [SDK artifact evidence](results/linux-sdk-buildroot.txt)

The final `make test` run passed the protocol suite with transmit backpressure, the 32 KiB address and linker checks, Spike, the privilege tests, DDR cache eviction, FENCE.I, writeback, resume, and the OpenSBI FW_JUMP/BASE/TIME test with the exact SDK firmware. It reached the freestanding Linux 6.12.10 PID 1 marker in 1,111.726 seconds of simulator wall time. The uncompressed image ran the Buildroot init process, presented the serial login, and accepted `root` over the framed console. RUN to shell took 1,871.500 seconds of simulator wall time. The post-login shell checks and the Linux HALT/RESUME marker remain open. That test was stopped after about 12 minutes without further console output. [Regression evidence](results/simulation-bram.txt), [Linux PID 1 transcript](results/linux-probe-final-bram.txt), [BusyBox transcript](results/linux-busybox-sdk-uncompressed.txt), [gzip timeout](results/linux-busybox-sdk-gzip.txt)

The board still identified as XC7S50 IDCODE `0x0362f093` and answered over `/dev/ttyUSB1` at 115200 baud with the 12 MHz standalone TCM configuration in reset-held state. The combined design remains pre-flash pending DDR setup and D-cache tag RAM hold closure.
