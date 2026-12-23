# Arty S7-50 RV64 SoC

Original in-order RV64 SystemVerilog core, framed PC management, ROM and a 128 KiB standalone TCM profile, and a DDR profile with 32 KiB TCM, Sv39, PMP, caches, CLINT, PLIC and a virtual UART. See [STATUS.md](STATUS.md) for the measured verification boundary. The Linux acceptance gate remains open.

## Run simulation

```sh
python3 -m pip install --target build/python -r host/requirements.txt
export PYTHONPATH="$PWD/build/python"
make check-tools
make test
```

The tests load the same LP64 bare-metal ELFs as the physical host CLI. The privileged guest executes on the original RTL. The DDR cache test uses a delayed memory model, and the Spike test compares ordered integer commits. Set `SOC_TRACE=build/trace.log` before running a simulation to save the RTL trace.

## Build and program

```sh
make bitstream PROFILE=single FREQ_MHZ=100
PLACER=static make bitstream PROFILE=single FREQ_MHZ=12 BAUD=115200
make flash PROFILE=single FREQ_MHZ=12 BAUD=115200 BOARD=arty-s7-50
```

OpenXC7 is expected at `/opt/openxc7/current`, or set `OPENXC7`. The build checks timing before assembling a bitstream. The flash target checks the JTAG ID for XC7S50 and loads FPGA SRAM. Use the Digilent FTDI interface ending in `if01-port0` for USB-UART.

```sh
./socctl --port "$PORT" --baud 115200 info
./socctl --port "$PORT" --baud 115200 load build/hello.elf
./socctl --port "$PORT" --baud 115200 run
./socctl --port "$PORT" --baud 115200 console
./socctl --port "$PORT" --baud 115200 bench build/alu.elf --repeat 5
python3 verification/integration.py --port "$PORT" --baud 115200
```

Use `make build/linux-tcm/hello.elf` for a bare-metal ELF linked for the DDR profiles. The standalone TCM remains at `0x20000000–0x2001ffff`. The combined DDR profiles use `0x20000000–0x20007fff`. The ELF loader queries the selected image's memory sizes before upload.

Press Ctrl-] to leave the framed console. Use RESET_HOLD to regain memory access on a stuck guest. The CPU and host share memory only at explicit ownership transitions. See [protocol.md](docs/protocol.md).

## DDR and Linux

```sh
make bitstream PROFILE=ddr-diagnostic FREQ_MHZ=12
make flash PROFILE=ddr-diagnostic FREQ_MHZ=12 BOARD=arty-s7-50
python3 verification/ddr.py --port "$PORT"
make linux-images
PLACER=static make bitstream PROFILE=linux-single FREQ_MHZ=12 SEED=6
```

The combined build requires closure on both the 12 MHz CPU and 83.33 MHz DDR controller clocks. See [STATUS.md](STATUS.md) for routed timing and the physical boot result. With a timing-closed combined image programmed, upload the SDK images through the framed UART.

```sh
./socctl --port "$PORT" boot-linux \
    --sbi build/linux/images/fw_jump.bin \
    --kernel build/linux/images/Image \
    --dtb build/linux/images/board.dtb
```

The DDR test overwrites scratch locations across the entire DDR address range. It probes walking bits and address aliases and checks a block transfer. Linux image builds pin Buildroot 2025.02.1, Linux 6.12.10, and OpenSBI 1.6 by archive SHA-256. The pinned DDR sources are retrieved into `build/vendor`. Original RTL uses an independently reset, single-outstanding mailbox between the management/CPU and DDR clock domains. The Linux boot runner in `verification/linux_boot.py` reports upload and shell timing separately.

The SDK writes `build/linux/images/fw_jump.bin`, `Image`, and `board.dtb`. The kernel embeds `build/linux/buildroot/images/rootfs.cpio` without gzip compression. Run `make test-busybox PROFILE=linux-single` to exercise the generated userspace on the simulated SoC. Set `SBI` and `LINUX_PROBE_IMAGES` to select the optional firmware and freestanding Linux probes included in `make test`.
