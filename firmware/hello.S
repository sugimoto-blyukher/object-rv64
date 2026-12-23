.section .text
.globl main
main:
    lui t0, 0x10000
    la t1, message
1:  lbu t2, 0(t1)
    beqz t2, 3f
2:  lbu t3, 20(t0)
    andi t3, t3, 32
    beqz t3, 2b
    sb t2, 0(t0)
    addi t1, t1, 1
    j 1b
3:  li a0, 0
    ret

.section .rodata
message:
    .asciz "Hello from RV64 TCM!\r\n"
