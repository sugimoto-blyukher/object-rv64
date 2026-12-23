.section .text
.globl main
main:
    lui t0, 0x10000
1:  lbu t1, 20(t0)
    andi t1, t1, 1
    beqz t1, 1b
    lbu t2, 0(t0)
2:  lbu t1, 20(t0)
    andi t1, t1, 32
    beqz t1, 2b
    sb t2, 0(t0)
    li t1, 10
    bne t2, t1, 1b
    li a0, 0
    ret
