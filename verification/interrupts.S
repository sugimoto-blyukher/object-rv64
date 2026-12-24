.option norvc
.section .text.init
.globl _start
_start:
    la t0, m_irq
    csrw mtvec, t0
    li s1, 0x02000000
    li s2, 0x02004000
    li s3, 0x10000000
    li s4, 0x0c200004
    li s5, 0
    li s6, 3
    li t0, 0x888
    csrw mie, t0
    csrsi mstatus, 8
    li t0, 1
    sw t0, (s1)
1:  beqz s5, 1b

    li s6, 7
    li s5, 0
    li t0, 0x0200bff8
    ld t0, (t0)
    addi t0, t0, 100
    sd t0, (s2)
2:  beqz s5, 2b

    li s6, 11
    li s5, 0
    li t0, 0x0c000004
    li t1, 1
    sw t1, (t0)
    li t0, 0x0c002000
    li t1, 2
    sw t1, (t0)
    li t0, 0x0c002080
    sw t1, (t0)             # also expose the pending source as SEIP
    li t1, 1
    sw t1, 4(s3)            # RX IRQ from the byte staged by the host
3:  beqz s5, 3b

    csrci mstatus, 8
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1f
    csrw pmpcfg0, t0
    la t0, s_irq
    csrw stvec, t0
    li t0, 2
    csrw mideleg, t0
    csrw sie, t0
    csrw mip, t0
    li t0, 0x802
    csrw mstatus, t0
    la t0, s_resume
    csrw mepc, t0
    li s5, 0
    mret

s_resume:
    beqz s5, fail
    li a0, 0
    j finish

m_irq:
    csrr t0, mcause
    li t1, 1
    slli t1, t1, 63
    or t1, t1, s6
    bne t0, t1, fail
    li t0, 3
    beq s6, t0, msip
    li t0, 7
    beq s6, t0, timer
    li t1, 32               # SBI timer-style read/modify/write of STIP
    csrrs t0, mip, t1
    andi t0, t0, 512
    beqz t0, fail           # CSR read includes the hardware SEIP level
    csrc mip, t1
    lw t0, (s4)             # claim UART source 1
    li t1, 1
    bne t0, t1, fail
    lw t0, (s3)
    li t1, 0x73
    bne t0, t1, fail
    sw zero, 4(s3)
    li t0, 1
    sw t0, (s4)             # complete UART interrupt
    csrr t0, mip
    andi t0, t0, 512
    bnez t0, fail           # unrelated CSR writes must not latch hardware SEIP
    li t1, 512
    csrs mip, t1
    csrrc t0, mip, t1
    andi t0, t0, 512
    beqz t0, fail           # M-mode can still set and clear software SEIP
    j m_return
timer:
    li t0, -1
    sd t0, (s2)
    j m_return
msip:
    sw zero, (s1)
m_return:
    li s5, 1
    mret

s_irq:
    csrr t0, scause
    li t1, 0x8000000000000001
    bne t0, t1, fail
    csrci sip, 2
    li s5, 1
    sret

fail:
    li a0, 1
finish:
    lui t0, 0x10002
    sw a0, (t0)
1:  wfi
    j 1b
