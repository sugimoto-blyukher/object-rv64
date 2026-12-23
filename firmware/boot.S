.section .text.init
.globl _start
_start:
    lui t0, 0x10001
    ld t1, 0(t0)
    ld a1, 8(t0)
    li a0, 0
    beqz t1, diagnostic
    jr t1

.org 0x40
diagnostic:
    lui t0, 0x10002
    lui t1, 0x41525
    addi t1, t1, 0x459
    sw t1, 0(t0)
1:  wfi
    j 1b
