# Implementation and verification status

The current 4 KiB + 4 KiB direct-mapped profile closed timing on the Arty S7-50, passed physical memory stress, and booted Linux 6.12.10 to a verified BusyBox shell using unmodified OpenSBI 1.6. [Final FPGA implementation](#final-fpga-implementation), [Physical Linux transcript](results/cache-final-linux.txt)

## Original baseline

The original RV64 SoC passed the bare-metal gate on the XC7S50 at a **12 MHz CPU clock and 115200 baud**. The separate DDR-only image also passed physical calibration and memory probes at 1 Mbaud. The combined Linux FPGA boot gate was still open at that point.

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

The board still identified as XC7S50 IDCODE `0x0362f093` and answered over `/dev/ttyUSB1` at 115200 baud with the 12 MHz standalone TCM configuration in reset-held state. At that baseline, the combined design was still pending DDR setup and D-cache tag RAM hold closure.

## Cache refactoring

The comparison starts at revision `fde547cbecc5d910040c6e6fc2c2f777ca204170`, using the original frame-RAM and synchronous block-tag design at static seed 6. The experimental DDR byte-index build used a different DDR controller netlist. The directly comparable baseline used the unmodified controller with 12 MHz CPU, 1 Mbaud, two ways and 128 sets in each cache.

The revised default uses one way and 128 sets per cache. Tag reads remain synchronous and use distributed RAM, which removes the direct path from the saved request-address registers to the tag BRAM data inputs. The cache lines remain 32 bytes, the combined profile still has 32 KiB of TCM, and the one-way elaboration has no way-selection muxes, second-way RAM, replacement state, or way bit in the flush counter.

Toolchain for this run is OpenXC7 `2026-12-15` with nextpnr-xilinx `7077312a`, chip database `a59e7c7de35a3d73`, Yosys `0.72+2 (3b0ab073e)`, Verilator `5.055 (v5.054-633-gca416bdfe)`, Spike `1.1.1-dev`, and openFPGALoader `1.2.0`. The DDR demo sources are pinned to `1201cfe408c1e4f149aed64a793f611ad153eeff`.

```sh
export PYTHONPATH=build/python
make test
make test-ddr test-ddr-privilege PROFILE=linux-single ICACHE_WAYS=2 DCACHE_WAYS=2
make test-ddr test-ddr-privilege PROFILE=linux-single ICACHE_SETS=64 ICACHE_WAYS=2 DCACHE_SETS=256
make test-ddr test-ddr-privilege PROFILE=linux-single ICACHE_SETS=256 DCACHE_SETS=32 DCACHE_WAYS=2
make test-ddr test-ddr-privilege PROFILE=linux-single ICACHE_SETS=2 DCACHE_SETS=1024 DCACHE_WAYS=2
DDR_TIMING=0 PLACER=static make bitstream PROFILE=linux-single FREQ_MHZ=12 BAUD=1000000 SEED=6 BOARD_OUT=build/cache-refactor/direct-baseline-route
```

| Simulation profile | CPU DDR workload cycles |
|---|---:|
| Original RTL, 128 sets × 2 ways on both caches | 1,681,339 |
| Revised 128 × 2 on both caches | 1,681,339 |
| Default 128 × 1 on both caches | 1,680,981 |
| I 64 × 2, D 256 × 1 | 1,681,339 |
| I 256 × 1, D 32 × 2 | 1,680,789 |
| I 2 × 1, D 1024 × 2 | 1,686,741 |

All rows used the same Verilator memory model and identical 256 KiB CPU DDR workload. Each retired 139,393 instructions and took no traps. The workload probes all four beats per cache line in DDR windows at both ends of the map and exercises instruction conflicts, self-modifying code, and a dirty halfword writeback at HALT. The refactored profiles also passed the existing Sv39 suite with page tables placed in DDR, including A/D updates. The protocol backpressure, TCM, Spike and OpenSBI regressions passed. The combined protocol ALU workload completed in 20,110 cycles in all five runs. All 40 cache module elaborations passed lint across the supported set counts, associativities, and read-only/writable options. The Makefile rejected invalid set counts and way counts. Linux 6.12.10 reached the freestanding PID 1 marker in 950.796 seconds of simulator wall time. [Simulation log](results/cache-refactor-simulation.txt), [Linux transcript](results/cache-direct-linux-probe.txt)

| Whole SoC synthesis | LUT1–LUT6 | FF | RAMB36E1 | RAMB18E1 |
|---|---:|---:|---:|---:|
| Original seed-6 synthesis | 20,384 | 8,719 | 12 | 9 |
| Revised default | 18,984 | 7,851 | 10 | 5 |

The revised netlist uses two RAMB36E1 for L1 data and 32 RAM128X1S for the tags. Synthesis saved 1,400 logic LUTs, 868 FFs, two RAMB36E1, and four RAMB18E1.


| Static seed 6 route | CPU estimated Fmax | DDR estimated Fmax | DDR setup slack | CPU hold failures | Packed LUT sites |
|---|---:|---:|---:|---:|---:|
| Original | 43.55 MHz | 72.42 MHz | −1.81 ns | 2 | 28,533 |
| Revised default, original DDR RTL | 45.32 MHz | 73.77 MHz | −1.56 ns | 0 reported | 27,187 |
| Same netlist, slack-prioritized router | 46.32 MHz | 73.78 MHz | −1.55 ns | 0 reported | 27,187 |

The initial revised route eliminated the tag memory hold violations and reached 12 MHz CPU timing. The DDR setup path still took 13.555 ns, with 10.630 ns in routing and 2.925 ns in logic, clock-to-Q and setup. The endpoints were both in lane 0's DDR calibration start-index register. The route using `--router2-slack-order --router2-bb-budget` instead ended at the Wishbone stall register from the stage 2 bank selector. That path took 13.553 ns, including 10.428 ns of routing. Neither route was assembled into a bitstream. [Default route report](results/cache-direct-seed6-timing.json), [Slack-prioritized route report](results/cache-direct-seed6-slack-timing.json)

The next implementation trials addressed the two DDR endpoints directly. Calibration offset tracking was narrowed to the eight reachable byte offsets. The bank-status query for Wishbone stall was moved ahead of anticipation and forwards anticipation's effects to the requested bank. The offset arithmetic, data, mask and pattern slices have a Yosys SAT proof. Yosys also proved all 3,957 matched controller equivalence cells for the anticipation change at the board parameters. [Calibration proof](results/linux-ddr-byte-index-proof.txt)

| DDR trial, static seed 6 | Packed LUT sites | CPU estimated Fmax | DDR estimated Fmax | DDR path logic and routing |
|---|---:|---:|---:|---:|
| Byte index and anticipation forwarding, slack-prioritized route | 26,350 | 44.03 MHz | 74.07 MHz | 3.475 ns and 10.026 ns |
| Same netlist with placement optimization at radius 2 for 10 rounds | 26,350 | 41.44 MHz | 72.74 MHz | 3.450 ns and 10.297 ns |

Both trials still ended at the Wishbone stall register from the stage 2 bank selector, with 22 logic arcs. A standalone placement reference cut from the same mapped netlist reached 53.96 MHz, so its placement was unsuitable for reuse. The next RTL trials compute readiness from the bank counters and forward stage 2 commands before anticipation. A separate variant computes per-bank predicates before selecting the bank. Both passed the same 3,957-cell equivalence check. [Anticipation timing report](results/cache-ddr-anticipation-timing.json), [Placement timing report](results/cache-ddr-placement-timing.json)


### First timing-closed build

Forwarding stage 2 readiness directly from the current bank counters closed timing with the default 4 KiB + 4 KiB direct-mapped configuration. The routed DDR critical path moved back to calibration, where the byte-index version took 11.737 ns. The 12 MHz CPU and 83.33 MHz DDR constraints stayed active throughout routing.

| Final static seed 6 build | Original | Revised |
|---|---:|---:|
| Synthesized LUT1–LUT6 | 20,384 | 18,063 |
| FF | 8,719 | 7,825 |
| RAMB36E1 | 12 | 10 |
| RAMB18E1 | 9 | 5 |
| Packed LUT sites | 28,533 | 26,266 |
| CPU estimated Fmax | 43.55 MHz | 46.80 MHz |
| CPU setup slack | +60.370 ns | +61.966 ns |
| DDR estimated Fmax | 72.42 MHz | 85.20 MHz |
| DDR setup slack | −1.809 ns | +0.263 ns |
| CPU hold violations | 2 at −0.05 ns | 0 reported |
| DDR path logic and routing | 2.600 ns and 11.209 ns | 2.150 ns and 9.587 ns |
| CPU path logic and routing | 4.389 ns and 18.574 ns | 4.808 ns and 16.559 ns |

The path logic column includes clock-to-Q and setup. OpenXC7 emitted its three existing warnings about the optional `-name`, `-add` and `-waveform` fields on the vendor's 100 MHz input clock. It derived the 12 MHz CPU and 83.33 MHz DDR constraints and reported zero timing errors after routing. [Closed timing report](results/cache-ddr-closed-timing.json)

Yosys proved all 3,957 matched controller equivalence cells for the complete timing change. Its induction step proved the remaining 319 cells after the byte-index relation was exposed as an equivalence point. The first assembly exposed four missing Project X-Ray entries for the RAMB36 port-B width flags. The build now adds them to an output-local Spartan-7 database copy after checking their encodings against the matching Artix-7 and Kintex-7 entries and the Spartan-7 masks. The installed database and routed FASM stay intact. [Controller equivalence proof](results/cache-ddr-equivalence.txt)

The timing-closed image programmed into XC7S50 SRAM over JTAG. Three physical runs passed the TCM checks, walking bits, 90 address probes spanning 256 MiB, the 8 KiB block transfer, and 256 KiB of CPU memory stress. CPU workload counts were 1,702,307, 1,702,239 and 1,702,264 cycles at 12 MHz. The median was 1,702,264 cycles for the same ELF used in simulation. The board also passed dirty eviction, FENCE.I, graceful writeback, HALT/RESUME, Sv39 translation with page tables in cached DDR, and the interrupt tests. The original combined build was held at the timing gate, so there is no equivalent physical cycle comparison. [Programming and memory-test log](results/cache-physical-memory.txt)


The bank-local predicate experiment reached 89.48 MHz DDR and 42.27 MHz CPU. Keeping the controller hierarchy through technology mapping and flattening it before placement reached 120.11 MHz DDR and 40.57 MHz CPU. Both were static seed-6 routes with the same constraints and zero reported hold violations. The first physically exercised route used the smaller readiness-forwarding change. The hierarchical route informed the final build after the Linux interrupt fix. [Bank-local timing report](results/cache-ddr-bank-lookup-timing.json), [Hierarchical mapping report](results/cache-ddr-hierarchical-timing.json)


### Linux interrupt recovery

The first physical Linux 6.12.10 boot reached the serial console but did not reach login within 300 seconds. Subsequent board samples repeatedly placed execution in the PLIC interrupt path, with about 1,220 traps per second. The directed regression showed that read/modify/write instructions targeting `mip` could latch the live hardware SEIP signal into the software pending bit while updating STIP. The corrected CSR logic still includes external SEIP in reads and applies writes to the software-pending state. The directed regression failed before the fix and passed after it, together with Spike, the DDR and Sv39 suites, and OpenSBI firmware handoff. [RISC-V privileged ISA](https://docs.riscv.org/reference/isa/priv/machine.html), [Directed regression and physical snapshots](results/cache-seip-regression.txt)


A diagnostic OpenSBI build on that same FPGA image cleared the software SEIP bit during its timer updates. With the original kernel and DTB, it got through Buildroot init, logged in as root, ran the shell and tmpfs checks, and printed both `SOC-LINUX-PASS` and `SOC-RESUME-PASS`. This isolated the interrupt defect before the corrected RTL was programmed. The final tests use the original, unmodified OpenSBI 1.6. [Diagnostic physical transcript](results/cache-linux-firmware-diagnostic.txt)

### Final FPGA implementation

The flat design with the SEIP correction closed at 83.61 MHz DDR with +0.040 ns setup slack. The selected build combines the bank-local readiness checks with separate DDR technology mapping through ABC9, then flattens the mapped design for static placement. With seed 6 and the slack-prioritized router, this gives +3.663 ns DDR setup slack and preserves the 12 MHz CPU clock. [Flat timing report](results/cache-seip-flat-timing.json), [Final timing report](results/cache-final-timing.json)

| Final static seed-6 comparison | Original two-way | Final direct-mapped |
|---|---:|---:|
| Synthesized LUT1–LUT6 | 20,384 | 18,047 |
| FF | 8,719 | 8,063 |
| RAMB36E1 | 12 | 10 |
| RAMB18E1 | 9 | 5 |
| Packed LUT sites | 28,533 | 26,247 |
| CPU estimated Fmax | 43.55 MHz | 44.04 MHz |
| CPU setup slack | +60.370 ns | +60.628 ns |
| DDR estimated Fmax | 72.42 MHz | 119.95 MHz |
| DDR setup slack | −1.809 ns | +3.663 ns |
| Hold violations | 2 CPU, each −0.05 ns | 0 reported |
| DDR path logic and routing | 2.600 ns and 11.209 ns | 1.425 ns and 6.912 ns |
| CPU path logic and routing | 4.389 ns and 18.574 ns | 5.102 ns and 17.603 ns |

A default Makefile rebuild matched the programmed FASM, configuration frames and bitstream payload byte for byte. [Build log and image hashes](results/cache-final-build.txt)

The final timing-closed bitstream passed three physical DDR and CPU stress runs. The CPU workloads took 1,702,269, 1,702,288, and 1,702,203 cycles, with a median of 1,702,269. The final image also passed the hardware SEIP regression, Sv39 and interrupts. The final `make test` run completed, including the freestanding Linux PID 1 probe at 837.913 seconds of simulator wall time. [Final physical memory log](results/cache-final-physical-memory.txt), [Final simulation log](results/cache-refactor-simulation.txt)


### Physical Linux boot

The stock SDK images uploaded with readback in 126.630 seconds. Linux 6.12.10 reached the BusyBox 1.37.0 root shell 717.898 seconds after RUN. The smoke test checked `uname -m` (`riscv64`), `/proc/cpuinfo` (`sv39`), `free`, tmpfs mount and file I/O, a child shell running `grep`, and `sleep 1`. It printed `SOC-LINUX-PASS` and then `SOC-RESUME-PASS` after a physical HALT/RESUME. The minimal kernel has networking disabled, so the stock Buildroot networking init script reported an unsupported socket syscall. The board was left running the verified image. [Physical Linux transcript](results/cache-final-linux.txt)

```sh
python3 verification/ddr_equivalence.py
make bitstream PROFILE=linux-single FREQ_MHZ=12 BAUD=1000000 SEED=6
make flash PROFILE=linux-single FREQ_MHZ=12 BAUD=1000000 SEED=6
export PYTHONPATH=build/python
python3 verification/ddr.py --port /dev/ttyUSB1 --baud 1000000 --cache
python3 verification/privilege.py --port /dev/ttyUSB1 --baud 1000000 --ddr-page-tables
python3 verification/linux_boot.py --port /dev/ttyUSB1 --baud 1000000 --repeat 1 --timeout 1200
```
