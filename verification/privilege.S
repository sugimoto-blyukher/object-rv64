.option norvc
.section .text.init
.globl _start
_start:
    la t0, failed
    csrw mtvec, t0
    # Permit the physical bus address space for S/U. Exercise NAPOT and lock.
    .ifdef DDR_PAGE_TABLES
    li s0, 0x81000000
    li s1, 0x81001000
    li s2, 0x81002000
    li t0, 0x200000cf
    sd t0, 16(s0)           # identity DDR leaf for reading the PTEs in S-mode
    sd zero, 24(s2)         # ensure the split-fetch second page is absent
    .else
    la s0, root
    la s1, level1
    la s2, level0
    .endif
    la s3, data_page
    addi t0, s3, 8
    srli t0, t0, 2
    csrw pmpaddr0, t0
    li t0, -1
    csrw pmpaddr1, t0
    li t0, 0x1f10
    csrw pmpcfg0, t0
    li t0, 0xcf
    sd t0, 0(s0)             # identity 1 GiB RWX supervisor leaf
    srli t0, s1, 2
    ori t0, t0, 1
    sd t0, 8(s0)
    srli t0, s2, 2
    ori t0, t0, 1
    sd t0, 0(s1)
    li t0, 0x080000cf
    sd t0, 8(s1)             # 2 MiB alias of TCM base
    srli t0, s3, 2
    ori t0, t0, 7            # R/W, A and D initially clear
    sd t0, 0(s2)
    la t0, user_code
    srli t0, t0, 2
    ori t0, t0, 0x59         # U/X/A
    sd t0, 8(s2)
    srli t0, s0, 12
    li t1, 0x8ffff00000000000
    or t0, t0, t1
    csrw satp, t0
    csrr t0, satp
    slli t0, t0, 4
    srli t0, t0, 48
    bnez t0, failed          # ASID WARL zero
    sfence.vma
    la t0, s_trap
    csrw stvec, t0
    li t0, 0xb120
    csrw medeleg, t0
    la t0, s_start
    csrw mepc, t0
    li t0, 0x800
    csrw mstatus, t0
    mret

s_start:
    li s4, 0x40000000
    li t0, 0x12345
    sd t0, (s4)
    ld t1, (s4)
    bne t0, t1, failed
    ld t2, (s2)
    andi t2, t2, 0xc0
    li t3, 0xc0
    bne t2, t3, failed
    li t0, 0x40200000
    lw t1, (t0)
    la t0, _start
    lw t2, (t0)
    bne t1, t2, failed

    # Mark the alias as a user page. SUM=0 blocks an S-mode load.
    ld t0, (s2)
    ori t0, t0, 16
    sd t0, (s2)
    sfence.vma
    li s5, 13
    ld t0, (s4)
    bnez s5, failed
    li t0, 0x40000
    csrs sstatus, t0
    ld t0, (s4)
    li t1, 0x12345
    bne t0, t1, failed
    addi s4, s4, 8
    li s5, 5
    lw t0, (s4)              # NA4 deny entry precedes permissive NAPOT
    bnez s5, failed
    # Sv39 noncanonical address must raise a page fault.
    li s4, 0x8000000000
    li s5, 13
    ld t0, (s4)
    bnez s5, failed

    # Enter U via an execute-only user alias and return through delegated ECALL.
    li t0, 0x40001000
    csrw sepc, t0
    li t0, 0x100
    csrc sstatus, t0
    li s5, 8
    sret
from_user:
    bnez s5, failed

    # First halfword is executable, but the next virtual page is absent.
    la t0, user_split
    srli t0, t0, 2
    ori t0, t0, 0x59
    sd t0, 16(s2)
    sfence.vma
    li s4, 0x40003000
    li s5, 12
    li t0, 0x40002ffe
    csrw sepc, t0
    li t0, 0x100
    csrc sstatus, t0
    sret
from_split:
    bnez s5, failed
    li a0, 0
    j finish
s_trap:
    csrr t0, scause
    bne t0, s5, failed
    li t1, 8
    beq t0, t1, user_trap
    li t1, 12
    beq t0, t1, split_trap
    csrr t0, stval
    bne t0, s4, failed
    csrr t0, sepc
    addi t0, t0, 4
    csrw sepc, t0
    li s5, 0
    sret
split_trap:
    csrr t0, stval
    bne t0, s4, failed
    csrr t0, sepc
    addi t0, t0, 2
    bne t0, s4, failed
    la t0, from_split
    j user_return
user_trap:
    la t0, from_user
user_return:
    csrw sepc, t0
    li t0, 0x100
    csrs sstatus, t0
    li s5, 0
    sret
failed:
    li a0, 1
finish:
    lui t0, 0x10002
    sw a0, (t0)
1:  j 1b

.balign 4096
user_code:
    ecall
    unimp

.balign 4096
user_split:
    .space 4094
    ecall

.bss
.balign 4096
    .ifndef DDR_PAGE_TABLES
root:      .skip 4096
level1:    .skip 4096
level0:    .skip 4096
    .endif
data_page: .skip 4096
