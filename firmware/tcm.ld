OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { TCM (rwx) : ORIGIN = 0x20000000, LENGTH = DEFINED(__tcm_bytes) ? __tcm_bytes : 128K }
PHDRS {
    text PT_LOAD FLAGS(5);
    data PT_LOAD FLAGS(6);
}
SECTIONS {
    .text : { *(.text.init) *(.text*) *(.rodata*) } > TCM :text
    .data : ALIGN(8) { *(.data*) *(.sdata*) } > TCM :data
    .bss (NOLOAD) : ALIGN(8) { *(.bss*) *(.sbss*) *(COMMON) } > TCM :data
    __stack_top = ORIGIN(TCM) + LENGTH(TCM);
    ASSERT(. <= __stack_top - 4096, "TCM image overlaps stack")
}
