/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** What U-mode code may and may not do on the SoC (docs/umode.md, step 2), with the PMP
** set as the Forth had it until 2026-12-17: region 2 R and X over the low 32 KB, the
** code's; region 1 R and W over the high 32 KB; region 3 R and W over the peripherals,
** 1 MB from 0x40000000; regions 8 to 10, the RP2350's hardwired ones, off on the SoC.
** MWINDOWS off: no window moves here (UmodeCheck.S tests them).
**
** U-mode runs a list of accesses; each trap is recorded with its cause, the handler
** skipping the instruction, and the list must give the causes in Expected:
**   a custom CSR (MWINDOWS), EDFTIME without EDFCTRL[2]: illegal (2, 2);
**   an ecall that sets EDFCTRL[2] (8); then EDFTIME, EDFPHASE, EDFRUN read: no trap;
**   a write to EDFTIME all the same, mret, wfi, h3.block, h3.unblock under
**   mstatus.TW: illegal (2, 2, 2, 2, 2);
**   a load from the low half: no trap; a store there (7); a store and a load in the
**   high half: no trap; a jump into the high half (1); the UART's FR read: no trap;
**   a load and a store at 0x40071000, in region 3 but no peripheral's, the UART's
**   atomic aliases the SoC does not have: the bus's error (5, 7); SIO's CPUID read,
**   outside every region (5); the ecall that ends it (8).
**
** Results: the marker 0x55504D50, the traps counted, the index of the first that
** differs plus one or 0, the value read back from the high half.
**   fpga/build-sim/soc_sim build-fpga/UpmpCheck.elf --cycles 200000 --dump Results 4 \
**     --dump Causes 16
*/

#define EDFCTRL  0xbc0
#define EDFTIME  0xbc1
#define EDFPHASE 0xbce
#define EDFRUN   0xbd7
#define MWINDOWS 0xbcc
#define MPP      0x1800
#define TW       (1 << 21)
#define HIGH     0x2000c000

    .section .bss
    .p2align 2
    .global Results
    .global Causes
Results:   .space 16
Causes:    .space 64
Count:     .space 4

    .section .rodata
    .p2align 2
Expected:
    .word 2, 2, 8, 2, 2, 2, 2, 2, 7, 1, 5, 7, 5, 8
    .equ  N_EXPECTED, 14

    .text
.option norvc

    .global main
main:
    la   t0, trap
    csrw mtvec, t0
    csrwi MWINDOWS, 0
    /* Region 1: the high 32 KB, RW. Region 2: the low 32 KB, RX. Region 3: 1 MB of
    ** peripherals, RW. */
    li   t0, (0x20008000 | (0x8000 / 2 - 1)) >> 2
    csrw pmpaddr1, t0
    li   t0, (0x20000000 | (0x8000 / 2 - 1)) >> 2
    csrw pmpaddr2, t0
    li   t0, (0x40000000 | (0x100000 / 2 - 1)) >> 2
    csrw pmpaddr3, t0
    /* NAPOT RW, RX, RW, R in bit 2 and X in bit 0 as the core reads them (the RP2350's
    ** erratum E6, docs/umode.md). */
    li   t0, (0x1e << 8) | (0x1d << 16) | (0x1e << 24)
    csrs pmpcfg0, t0
    li   t0, TW
    csrs mstatus, t0
    la   t0, ucode
    csrw mepc, t0
    li   t0, MPP
    csrc mstatus, t0
    mret

back:
    /* The causes against Expected. */
    la   t0, Count
    lw   t1, 0(t0)
    la   a0, Results
    sw   t1, 4(a0)
    li   t2, 0
    la   a1, Causes
    la   a2, Expected
    li   a3, N_EXPECTED
1:  bge  t2, a3, 3f
    lw   a4, 0(a1)
    lw   a5, 0(a2)
    addi t2, t2, 1
    addi a1, a1, 4
    addi a2, a2, 4
    beq  a4, a5, 1b
    sw   t2, 8(a0)
    j    4f
3:  beq  t1, a3, 4f
    addi t2, a3, 1                  /* as many matched, but more or fewer traps */
    sw   t2, 8(a0)
4:  li   t1, 0x55504d50
    sw   t1, 0(a0)
5:  j    5b

/* U-mode. */
ucode:
    csrr a0, MWINDOWS
    csrr a0, EDFTIME
    li   a0, 1
    ecall                           /* EDFCTRL[2] on */
    csrr a0, EDFTIME
    csrr a0, EDFPHASE
    csrr a0, EDFRUN
    csrw EDFTIME, zero
    mret
    wfi
    .word 0x00002033                /* h3.block: slt x0, x0, x0 */
    .word 0x00102033                /* h3.unblock: slt x0, x0, x1 */
    li   t0, 0x20000100
    lw   a0, 0(t0)
    sw   a0, 0(t0)
    li   t0, HIGH
    li   a0, 0x600dcafe
    sw   a0, 0(t0)
    lw   a1, 0(t0)
    jalr ra, t0                     /* returns to the next instruction through ra */
    li   t0, 0x40070018
    lw   a0, 0(t0)
    li   t0, 0x40071000
    lw   a0, 0(t0)
    sw   a0, 0(t0)
    li   t0, 0xd0000000
    lw   a0, 0(t0)
    li   a0, 0
    ecall                           /* the end */
6:  j    6b

    .p2align 2
trap:
    csrr t5, mcause
    la   t3, Count
    lw   t4, 0(t3)
    slli t6, t4, 2
    la   t2, Causes
    add  t2, t2, t6
    sw   t5, 0(t2)
    addi t4, t4, 1
    sw   t4, 0(t3)
    li   t6, 8
    bne  t5, t6, 2f
    beqz a0, 1f
    /* ecall 1: EDFCTRL[2] on, the unit itself left off. */
    csrsi EDFCTRL, 4
    j    2f
1:  /* ecall 0: back to M-mode, with the value read back from the high half. */
    la   t3, Results
    sw   a1, 12(t3)
    la   t3, back
    csrw mepc, t3
    li   t3, MPP
    csrs mstatus, t3
    mret
2:  li   t6, 1
    bne  t5, t6, 3f
    csrw mepc, ra                   /* the jump's fault: back after it */
    mret
3:  csrr t3, mepc
    addi t3, t3, 4
    csrw mepc, t3
    mret
