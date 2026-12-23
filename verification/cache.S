.option norvc
.section .text.init
.globl _start
_start:
    li s0, 0x80000000
    li s1, 0x80001000
    li s2, 0x80002000
    li t0, 0x1111222233334444
    sd t0, 0(s0)
    li t0, 0x5555666677778888
    sd t0, 0(s1)
    li t0, 0x9999aaaabbbbcccc
    sd t0, 0(s2)               # third tag in the same set triggers eviction
    ld t0, 0(s0)
    li t1, 0x1111222233334444
    bne t0, t1, failure
    ld t0, 0(s1)
    li t1, 0x5555666677778888
    bne t0, t1, failure
    # Install and then overwrite a function in DDR.
    li s3, 0x80003000
    li t0, 0x0000806700700513  # addi a0, zero, 7; ret
    sd t0, 0(s3)
    fence.i
    jalr s3
    li t0, 7
    bne a0, t0, failure
    li t0, 0x0000806700900513  # addi a0, zero, 9; ret
    sd t0, 0(s3)
    fence.i
    jalr s3
    li t0, 9
    bne a0, t0, failure
    # Last write must survive a graceful HALT through a host read.
    li t0, 0xa55a
    sh t0, 6(s2)
    li a0, 0
    j finish
failure:
    li a0, 1
finish:
    lui t0, 0x10002
    sw a0, (t0)
1:  wfi
    j 1b
