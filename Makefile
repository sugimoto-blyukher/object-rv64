SHELL := /bin/bash
.DELETE_ON_ERROR:
PROFILE ?= single
DDR_PROFILES := linux-single linux-uncached ddr-diagnostic
FREQ_MHZ ?= $(if $(filter $(DDR_PROFILES),$(PROFILE)),12,100)
BAUD ?= 1000000
SEED ?= $(if $(filter linux-single,$(PROFILE)),6,1)
OPENXC7 ?= /opt/openxc7/current
ICACHE_SETS ?= 128
ICACHE_WAYS ?= 1
DCACHE_SETS ?= 128
DCACHE_WAYS ?= 1
CACHE_ARGS := ICACHE_SETS=$(ICACHE_SETS) ICACHE_WAYS=$(ICACHE_WAYS) DCACHE_SETS=$(DCACHE_SETS) DCACHE_WAYS=$(DCACHE_WAYS)
CACHE_CONFIG := i$(ICACHE_SETS)x$(ICACHE_WAYS)-d$(DCACHE_SETS)x$(DCACHE_WAYS)
XTOOLS ?= riscv64-linux-gnu-
PYTHON ?= python3
RVFLAGS := -march=rv64imac_zicsr_zifencei -mabi=lp64
RTL := $(wildcard rtl/core/*.sv rtl/host/*.sv rtl/soc/*.sv)
SUPERVISOR := $(if $(filter privileged linux-single linux-uncached,$(PROFILE)),1,0)
REGISTER_WRITEBACK := $(if $(filter single-writeback,$(PROFILE)),1,0)
SIM_CACHES := $(if $(filter linux-uncached,$(PROFILE)),0,1)
SIM_DDR := $(if $(filter linux-single linux-uncached,$(PROFILE)),1,0)
FETCH_REUSE := $(if $(filter single-no-fetch-reuse,$(PROFILE)),0,1)
SIM := build/sim-$(PROFILE)$(if $(filter 1,$(SIM_DDR)),-$(CACHE_CONFIG))/Vsoc
BOARD ?= arty-s7-50
BOARD_OUT := build/arty-$(PROFILE)-$(FREQ_MHZ)MHz-$(BAUD)-seed$(SEED)$(if $(filter $(DDR_PROFILES),$(PROFILE)),-$(CACHE_CONFIG))

.PHONY: all check-tools check-cache sim test bitstream flash linux-images
all: sim
check-tools:
	@for t in yosys verilator nextpnr-xilinx fasm2frames xc7frames2bit spike veryl openFPGALoader dtc $(XTOOLS)as $(XTOOLS)ld $(XTOOLS)gcc; do command -v $$t || printf 'missing: %s\n' "$$t"; done
	@$(PYTHON) -c 'import serial, elftools; print("serial and ELF dependencies available")' || true
	@ls -l /dev/serial/by-id 2>/dev/null || true

check-cache:
	@for sets in "$(ICACHE_SETS)" "$(DCACHE_SETS)"; do \
	    case "$$sets" in 2|4|8|16|32|64|128|256|512|1024) ;; \
	        *) echo 'Cache sets must be powers of two from 2 to 1024.' >&2; exit 1 ;; esac; \
	done
	@for ways in "$(ICACHE_WAYS)" "$(DCACHE_WAYS)"; do \
	    case "$$ways" in 1|2) ;; \
	        *) echo 'Cache ways must be 1 or 2.' >&2; exit 1 ;; esac; \
	done

build:
	mkdir -p $@
build/%.o: firmware/%.S | build
	$(XTOOLS)as $(RVFLAGS) -o $@ $<
build/boot.elf: build/boot.o
	$(XTOOLS)ld -m elf64lriscv -Ttext=0x10000 -o $@ $<
build/boot.bin: build/boot.elf
	$(XTOOLS)objcopy -O binary $< $@
build/boot.hex: build/boot.bin
	$(PYTHON) -c 'from pathlib import Path; d=Path("$<").read_bytes(); assert len(d)<=8192; d=d.ljust(8192,bytes(1)); print("\n".join(d[i:i+8][::-1].hex() for i in range(0,len(d),8)))' > $@
build/%.elf: build/%.o build/crt0.o firmware/tcm.ld
	$(XTOOLS)ld -m elf64lriscv -T firmware/tcm.ld -o $@ build/crt0.o $<

$(SIM): $(RTL) verification/sim.cpp build/boot.hex | check-cache
	verilator --cc --exe --build --assert -j 4 --top-module soc -GFETCH_REUSE=$(FETCH_REUSE) -GSUPERVISOR=$(SUPERVISOR) -GHAS_DDR=$(SIM_DDR) -GENABLE_CACHES=$(SIM_CACHES) -GREGISTER_WRITEBACK=$(REGISTER_WRITEBACK) $(if $(filter 1,$(SIM_DDR)),$(addprefix -G,$(CACHE_ARGS))) -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND --Mdir $(dir $@) $(RTL) $(abspath verification/sim.cpp)
ifeq ($(SIM_DDR),1)
sim: test-ddr
else
sim: $(SIM) build/hello.elf build/echo.elf build/alu.elf
	$(PYTHON) verification/integration.py --sim $(SIM)
endif

test: sim
	$(MAKE) sim PROFILE=single-no-fetch-reuse
	$(PYTHON) verification/spike_compare.py
	$(MAKE) test-privilege PROFILE=privileged
	$(MAKE) test-ddr test-ddr-privilege PROFILE=linux-single
	$(MAKE) test-linux-protocol PROFILE=linux-single

	@if test -s "$(SBI)"; then $(MAKE) test-opensbi PROFILE=linux-single; \
	else printf '%s\n' 'OpenSBI test requires fw_jump.bin. Set SBI or run make linux-images.'; fi
	@if test -s "$(LINUX_PROBE_IMAGES)/Image"; then $(MAKE) test-linux-probe PROFILE=linux-single; \
	else printf '%s\n' 'Linux probe requires a kernel with the freestanding PID 1 image.'; fi

bitstream: build/boot.hex | check-cache
	@test "$(PROFILE)" = single -o "$(PROFILE)" = single-no-fetch-reuse -o "$(PROFILE)" = linux-single -o "$(PROFILE)" = ddr-diagnostic -o "$(PROFILE)" = single-writeback -o "$(PROFILE)" = linux-uncached
	@test "$(FREQ_MHZ)" = 100 -o "$(FREQ_MHZ)" = 12
	OPENXC7="$(OPENXC7)" SEED="$(SEED)" BAUD="$(BAUD)" FETCH_REUSE="$(FETCH_REUSE)" PROFILE="$(PROFILE)" REGISTER_WRITEBACK="$(REGISTER_WRITEBACK)" FREQ_MHZ="$(FREQ_MHZ)" $(CACHE_ARGS) bash rtl/board/build.sh "$(BOARD_OUT)"
flash: check-cache
	@test "$(BOARD)" = arty-s7-50
	@test -f "$(BOARD_OUT)/timing-passed" -a -s "$(BOARD_OUT)/arty.bit" || \
	    { echo 'No timing-closed bitstream in $(BOARD_OUT).' >&2; exit 1; }
	@set -o pipefail; { openFPGALoader --detect -b arty_s7_50 | tee "$(BOARD_OUT)/jtag.log"; } && rg -q 'idcode 0x0?362f093' "$(BOARD_OUT)/jtag.log"
	openFPGALoader -b arty_s7_50 "$(BOARD_OUT)/arty.bit"

linux-images:
	bash os/scripts/build-images.sh

build/linux/images/board.dtb: os/dts/arty-s7-50.dts
	mkdir -p $(dir $@)
	dtc -I dts -O dtb -o $@ $<

build/int-%.o: verification/%.S | build
	$(XTOOLS)as $(RVFLAGS) -o $@ $<
build/int-%.elf: build/int-%.o firmware/tcm.ld
	$(XTOOLS)ld -m elf64lriscv -T firmware/tcm.ld -o $@ $<

.PHONY: test-privilege test-ddr-privilege
test-privilege: $(SIM) build/int-privilege.elf build/int-interrupts.elf
	$(PYTHON) verification/privilege.py --sim $(SIM)

build/int-privilege-ddr.o: verification/privilege.S | build
	$(XTOOLS)as $(RVFLAGS) --defsym DDR_PAGE_TABLES=1 -o $@ $<
build/int-privilege-ddr.elf: build/int-privilege-ddr.o firmware/tcm.ld
	$(XTOOLS)ld -m elf64lriscv --defsym=__tcm_bytes=32768 -T firmware/tcm.ld -o $@ $<
test-ddr-privilege: $(SIM) build/int-privilege-ddr.elf build/int-interrupts.elf
	$(PYTHON) verification/privilege.py --sim $(SIM) --ddr-page-tables

build/linux-tcm/%.elf: build/%.o build/crt0.o firmware/tcm.ld
	mkdir -p $(dir $@)
	$(XTOOLS)ld -m elf64lriscv --defsym=__tcm_bytes=32768 -T firmware/tcm.ld -o $@ build/crt0.o $<

build/cache.o: verification/cache.S | build
	$(XTOOLS)as $(RVFLAGS) -o $@ $<
build/cache.elf: build/cache.o firmware/tcm.ld
	$(XTOOLS)ld -m elf64lriscv --defsym=__tcm_bytes=32768 -T firmware/tcm.ld -o $@ $<

.PHONY: test-ddr
test-ddr: $(SIM) build/cache.elf build/linux-tcm/hello.elf
	$(PYTHON) verification/ddr.py --sim $(SIM) $(if $(filter 1,$(SIM_CACHES)),--cache,--direct)

build/sbi_handoff.bin: verification/sbi_handoff.S | build
	$(XTOOLS)as $(RVFLAGS) -o build/sbi_handoff.o $<
	$(XTOOLS)ld -Ttext=0x80200000 -o build/sbi_handoff.elf build/sbi_handoff.o
	$(XTOOLS)objcopy -O binary build/sbi_handoff.elf $@

.PHONY: test-opensbi
SBI ?= build/linux/images/fw_jump.bin
test-opensbi: $(SIM) build/sbi_handoff.bin build/linux/images/board.dtb
	$(PYTHON) verification/opensbi_probe.py --sim $(SIM) --sbi "$(SBI)"

build/linux-init.elf: verification/linux_init.S | build
	$(XTOOLS)as $(RVFLAGS) -o build/linux-init.o $<
	$(XTOOLS)ld -m elf64lriscv -o $@ build/linux-init.o

build/initramfs-probe.list: build/linux-init.elf
	printf '%s\n' 'dir /dev 0755 0 0' 'nod /dev/console 0600 0 0 c 5 1' \
	    'file /init $(abspath $<) 0755 0 0' > $@

LINUX_PROBE_IMAGES ?= build/probe-images/linux-boot
.PHONY: test-linux-probe test-busybox
test-linux-probe: $(SIM)
	$(PYTHON) verification/linux_boot.py --sim $(SIM) --images "$(LINUX_PROBE_IMAGES)" --repeat 1 --until 'SOC-LINUX-INIT PASS' --timeout 1800
test-busybox: $(SIM)
	$(PYTHON) verification/linux_boot.py --sim $(SIM) --repeat 1 --timeout 2400

.PHONY: test-linux-protocol
test-linux-protocol: $(SIM) build/linux-tcm/hello.elf build/linux-tcm/echo.elf build/linux-tcm/alu.elf
	SOC_TX_STALL=1 $(PYTHON) verification/integration.py --sim $(SIM) --linux-profile
