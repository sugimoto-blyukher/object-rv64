.section .text
.globl main
main:
    li t0, 1000
    li t1, 0
    li t2, 1
1:  add t1, t1, t2
    addi t2, t2, 1
    addi t0, t0, -1
    bnez t0, 1b
    li t0, 500500
    sub a0, t1, t0
    snez a0, a0
    ret
