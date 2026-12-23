/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** An image whose answer soc_sim --masking must give (tools/check_masking.py): without
** the kernel, core 0 raises its software interrupt while mstatus.MIE is 0 and holds it
** back for a loop of HOLD turns, twice, then masks for as long with none pending, and
** holds it back by its bit of mie, MIE at 1. Then it takes that bit and the external
** interrupts' off, one within the other, and last takes the same interrupt three times
** at the same place. The loops' lengths, in cycles, go to Results, its first word the
** marker.
**
**   fpga/build-sim/soc_sim build-fpga/MaskCheck.elf --masking --dump Results 7 \
**     | tools/check_masking.py
*/
#define HOLD      200
#define SOFTIRQ   0xd00001a0   /* SIO RISCV_SOFTIRQ: bit 0 raises core 0, bit 8 clears it */
#define MARKER    0x4d41534b   /* "MASK" */

    .text
    .global main
main:                                /* called by _start (edf_a.S) */
    la   t0, Handler
    csrw mtvec, t0
    csrci mcountinhibit, 1           /* mcycle counts, stopped at reset */
    li   t0, 8                       /* MSIE alone */
    csrw mie, t0
    li   s0, SOFTIRQ
    la   s1, Results
    li   s2, 0                       /* interrupts taken */
    li   s4, 0
    csrsi mstatus, 8

    .global HeldFirst
HeldFirst:                           /* the interrupt pending all along */
    csrci mstatus, 8
    li   t0, 1
    sw   t0, 0(s0)
    csrr a0, mcycle
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrr a1, mcycle
    csrsi mstatus, 8
    sub  a1, a1, a0
    sw   a1, 4(s1)

    .global HeldSecond
HeldSecond:                          /* pending from the middle on */
    csrci mstatus, 8
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    li   t0, 1
    sw   t0, 0(s0)
    csrr a0, mcycle
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrr a1, mcycle
    csrsi mstatus, 8
    sub  a1, a1, a0
    sw   a1, 8(s1)

    .global HeldNone
HeldNone:                            /* masked, nothing pending */
    csrci mstatus, 8
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrsi mstatus, 8

    .global HeldSource
HeldSource:                          /* pending all along, its source off in mie */
    csrci mie, 8
    li   t0, 1
    sw   t0, 0(s0)
    csrr a0, mcycle
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrr a1, mcycle
    csrsi mie, 8
    sub  a1, a1, a0
    sw   a1, 16(s1)

    li   t2, 0x800                   /* MEIE, none of Xh3irq's own enabled */
    csrs mie, t2
    csrr a0, mcycle
    .global SourceOuter
SourceOuter:                         /* off first, back first */
    csrci mie, 8
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    .global SourceInner
SourceInner:
    csrc mie, t2
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrsi mie, 8
    li   t1, HOLD
    .p2align 2                       /* each loop fetched alike, two cycles a turn */
1:  addi t1, t1, -1
    bnez t1, 1b
    csrs mie, t2
    csrr a1, mcycle
    sub  a1, a1, a0
    sw   a1, 20(s1)

    li   t2, 3                       /* its mepc and mcause the same each time */
    li   s3, 0
    .p2align 2
1:  li   t0, 1
    sw   t0, 0(s0)
    .rept 16
    nop
    .endr
    csrr t1, mepc
    beq  t1, s3, 2f                  /* counts the places it was taken at */
    mv   s3, t1
    addi s4, s4, 1
2:  addi t2, t2, -1
    bnez t2, 1b
    sw   s4, 24(s1)
    sw   s2, 12(s1)
    li   t0, MARKER
    sw   t0, 0(s1)
2:  j    2b

    .p2align 2
Handler:                             /* clears the request */
    li   t0, 0x100
    sw   t0, 0(s0)
    lw   zero, 0(s0)                 /* the write done before the mret */
    addi s2, s2, 1
    mret

    .section .bss
    .p2align 2
    .global Results
    .type Results, @object
    .size Results, 28
Results:
    .space 28
