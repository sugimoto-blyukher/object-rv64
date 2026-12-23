# Build inputs

The measured environment used the OSS CAD Suite and OpenXC7 builds dated 2026-12-15, Yosys 0.72+2 (3b0ab073e), Verilator 5.055 development build (v5.054-633-gca416bdfe), GNU RISC-V binutils 2.46, Spike revision 129eaa195093de986dda812ba283f923f6883062, and DTC 1.7.2. Veryl 0.23.0 was installed. This implementation uses SystemVerilog throughout to keep the simulation and FPGA flow on the same source. The host packages are pinned in `host/requirements.txt`.

The Arty pin assignments follow Digilent's Rev. E constraints. JTAG identified the attached device as XC7S50, IDCODE 0x0362f093. The USB descriptors do not establish the PCB revision. Matching XDC assignments were verified electrically on the 100 MHz and UART pins with the standalone loopback target. [Digilent Rev. E master constraints](https://github.com/Digilent/digilent-xdc/blob/master/Arty-S7-50-Master.xdc)

The DDR diagnostic and Linux FPGA profile use the controller and PHY from the OpenXC7 demo project pinned at 1201cfe408c1e4f149aed64a793f611ad153eeff. The vendor download retains its license files and source notices. The build creates local copies that scope the controller's loop indices and let the PHY clock generator share an explicit oscillator input buffer. [OpenXC7 DDR source and notices](https://github.com/openXC7/demo-projects/tree/1201cfe408c1e4f149aed64a793f611ad153eeff/ddr3-test-arty-s7)

Buildroot, OpenSBI and Linux retain their upstream license terms. The Linux SDK script prepares each source under `build/linux/src` and builds out of tree. The Buildroot configuration uses the custom RV64IMAC architecture and LP64 ABI. The image build checks the linked ELF ABI and size before it reports artifacts ready.
