# Freestanding PID 1 probe for the real Linux kernel, independent of BusyBox.
.text
.globl _start
_start:
    la a0, uts
    li a7, 160                 # uname
    ecall
    bnez a0, failed
    la t0, uts
    addi t0, t0, 260            # machine field in struct new_utsname
    la t1, machine
1:  lbu t2, 0(t0)
    lbu t3, 0(t1)
    bne t2, t3, failed
    addi t0, t0, 1
    addi t1, t1, 1
    bnez t3, 1b
    la a1, success
    li a2, 20
    j output
failed:
    la a1, failure
    li a2, 20
output:
    li a0, 1
    li a7, 64                   # write
    ecall
2:  la a0, pause
    li a1, 0
    li a7, 101                  # nanosleep
    ecall
    j 2b

.section .rodata
machine: .asciz "riscv64"
success: .ascii "SOC-LINUX-INIT PASS\n"
failure: .ascii "SOC-LINUX-INIT FAIL\n"
.balign 8
pause: .dword 1, 0

.bss
.balign 16
uts: .skip 390
