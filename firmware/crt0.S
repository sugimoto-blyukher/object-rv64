.section .text.init
.globl _start
_start:
    la sp, __stack_top
    call main
    lui t0, 0x10002
    sw a0, 0(t0)
1:  wfi
    j 1b
