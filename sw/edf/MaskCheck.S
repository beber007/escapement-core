/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** An image whose answer soc_sim --masking must give (tools/check_masking.py): without
** the kernel, core 0 raises its software interrupt while mstatus.MIE is 0 and holds it
** back for a loop of HOLD turns, twice, then masks for as long with none pending. The
** loops' lengths, in cycles, go to Results, its first word the marker.
**
**   fpga/build-sim/soc_sim build-fpga/MaskCheck.elf --masking --dump Results 4 \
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
    .size Results, 16
Results:
    .space 16
