.option norvc
.section .text.init
.globl _start
_start:
    li s0, 0x80000000
    li s1, 0x80008000
    li s2, 0x80010000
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
    # Exercise another instruction tag in the same set with no intervening
    # FENCE.I. The write is flushed before either function is fetched.
    li s4, 0x8000b000
    li t0, 0x0000806700b00513  # addi a0, zero, 11; ret
    sd t0, 0(s4)
    fence.i
    jalr s3
    li t0, 9
    bne a0, t0, failure
    jalr s4
    li t0, 11
    bne a0, t0, failure
    jalr s3
    li t0, 9
    bne a0, t0, failure

    # Cover every 32-byte line of a 128 KiB window at each end of DDR.
    # Verify all four beats after writeback and refill under sustained conflict.
    li s3, 0x80020000
    li s4, 0x8ffe0000
    li s5, 0x90000000
    mv t0, s3
    mv t1, s4
write_lines:
    sd t0, 0(t0)
    sd t1, 8(t0)
    not t2, t0
    not t3, t1
    sd t2, 16(t0)
    sd t3, 24(t0)
    sd t1, 0(t1)
    sd t0, 8(t1)
    sd t3, 16(t1)
    sd t2, 24(t1)
    addi t0, t0, 32
    addi t1, t1, 32
    bne t1, s5, write_lines
    mv t0, s3
    mv t1, s4
read_lines:
    ld t4, 0(t0)
    bne t4, t0, failure
    ld t4, 8(t0)
    bne t4, t1, failure
    not t2, t0
    not t3, t1
    ld t4, 16(t0)
    bne t4, t2, failure
    ld t4, 24(t0)
    bne t4, t3, failure
    ld t4, 0(t1)
    bne t4, t1, failure
    ld t4, 8(t1)
    bne t4, t0, failure
    ld t4, 16(t1)
    bne t4, t3, failure
    ld t4, 24(t1)
    bne t4, t2, failure
    addi t0, t0, 32
    addi t1, t1, 32
    bne t1, s5, read_lines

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
