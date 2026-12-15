/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Core 1's ROM (fpga/soc_rom.v), where it starts: what the RP2350's bootrom does on its
** core 1, as Escapement's OSLaunchCore1 expects it (Escapement_Core1.c). It empties the
** FIFO from core 0, sends a 0 to announce itself, then echoes each word core 0 sends.
** The words must come as 0, 0, 1, then any three: the vector table, the stack pointer
** and the entry point. A 0 also empties the FIFO from core 0 first. A word out of that
** sequence starts it again, a 0 counted as its first; core 0 starts again too, on an
** echo it did not send. Then mtvec takes the vector table (bit 0 set: vectored), sp the
** stack pointer, and the core jumps to the entry point.
**
** It waits in h3.block, woken by core 0's h3.unblock, and follows each word it sends
** with h3.unblock, as the Hazard3's SEV. No load from the ROM: constants are built in
** registers, so that the ROM is on core 1's instruction port alone.
**
** make -C fpga rom assembles it into core1_rom.vh, which soc_rom.v includes.
*/

    .equ SIO,     0xd0000000
    .equ FIFO_ST, 0x50
    .equ FIFO_WR, 0x54
    .equ FIFO_RD, 0x58

    .macro BLOCK
    slt  x0, x0, x0         /* h3.block */
    .endm
    .macro UNBLOCK
    slt  x0, x0, x1         /* h3.unblock */
    .endm

    .section .text
    .global _start
_start:
    li   s0, SIO
    call drain
    li   a0, 0
    call push
    li   s1, 0              /* the place in the sequence */
next_word:
    call pop
    bnez a0, 1f
    call drain
    UNBLOCK                 /* core 0 may wait for room in its FIFO */
1:  call push               /* the echo */
    li   t1, 3
    bgeu s1, t1, take       /* 3 to 5: the three words, as they come */
    li   t2, 2              /* 0 to 2: 0, 0, 1; t2 the word expected */
    sub  t2, s1, t2
    seqz t2, t2
    beq  a0, t2, advance
    seqz s1, a0             /* out of sequence: a 0 counts as the first */
    j    next_word
take:
    beq  s1, t1, 3f
    li   t1, 4
    beq  s1, t1, 4f
    mv   s4, a0             /* the entry point */
    j    advance
3:  mv   s2, a0             /* the vector table */
    j    advance
4:  mv   s3, a0             /* the stack pointer */
advance:
    addi s1, s1, 1
    li   t1, 6
    bltu s1, t1, next_word
    csrw mtvec, s2
    mv   sp, s3
    jr   s4

/* drain: empties the FIFO from core 0. */
drain:
    lw   t0, FIFO_ST(s0)
    andi t0, t0, 1          /* VLD */
    beqz t0, 1f
    lw   t0, FIFO_RD(s0)
    j    drain
1:  ret

/* push: sends a0 to core 0, waiting for room, then wakes it. */
push:
    lw   t0, FIFO_ST(s0)
    andi t0, t0, 2          /* RDY */
    bnez t0, 1f
    BLOCK
    j    push
1:  sw   a0, FIFO_WR(s0)
    UNBLOCK
    ret

/* pop: returns in a0 the next word from core 0, waiting for one. */
pop:
    lw   t0, FIFO_ST(s0)
    andi t0, t0, 1          /* VLD */
    bnez t0, 1f
    BLOCK
    j    pop
1:  lw   a0, FIFO_RD(s0)
    ret
