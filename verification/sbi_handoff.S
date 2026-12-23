.option norvc
.text
.globl _start
_start:
    bnez a0, fail
    li t0, 0x88000000
    bne a1, t0, fail
    csrr t0, satp
    bnez t0, fail

    # SBI BASE probe across the S-to-M trap and return.
    li a7, 0x10
    li a6, 0
    ecall
    bnez a0, fail
    beqz a1, fail

    la t0, supervisor_timer
    csrw stvec, t0
    li s0, 0
    li t0, 32
    csrs sie, t0
    csrsi sstatus, 2
    rdtime a0
    addi a0, a0, 200
    li a7, 0x54494d45
    li a6, 0
    ecall
    bnez a0, fail
1:  bnez s0, 2f
    wfi
    j 1b
2:  li a0, 0
    j finish

supervisor_timer:
    csrr t0, scause
    li t1, 0x8000000000000005
    bne t0, t1, fail
    li t0, 32
    csrc sie, t0
    li s0, 1
    sret
fail:
    li a0, 1
finish:
    lui t0, 0x10002
    sw a0, (t0)
1:  wfi
    j 1b
