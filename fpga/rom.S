/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The ROM both cores start in, at 0 on their instruction ports (fpga/soc_rom.v). Core 0
** boots, as the RP2350's bootrom does from its flash; core 1 waits to be launched, as on
** the RP2350's core 1. No load from the ROM: constants are built in registers, so that
** the ROM is on the instruction ports alone.
**
** Core 0, in order:
** - FIRE1 (GPIO 10) held: the SRAM as it is, at 0x20000000, the flash left alone.
** - A RAM image asked through the watchdog's scratch registers, as the RP2350's bootrom
**   takes one (pico-sdk's BOOT_TYPE_RAM_IMAGE): SCRATCH4 and SCRATCH7 0xb007c0d3,
**   SCRATCH6 3; then core 0 jumps to SCRATCH2, the image's start. tools/fpga_run.py
**   asks it, so that a watchdog's reset starts the image the debugger loaded again, not
**   the flash's. The registers keep it until the bitstream is loaded again.
** - Else the flash, through QMI (soc_qmi.v): first its status read until it is not
**   busy, as a reset may come while software erases or programs it, 2^20 times at most,
**   then core 0 waits in the ROM; then the image's header, at 0x400000 in the flash,
**   after the bitstream: the magic "ESCB", the image's size in bytes (4 to 64 KiB, a
**   multiple of 4), its entry point, and the FNV-1a sum of the size, the entry point and
**   the image's words, as tools/mkflash.py writes them. The image, its
**   .bss included, is copied to 0x20000000 and its sum checked; core 0 jumps to its
**   entry. A header of a wrong size or a wrong sum: core 0 waits in the ROM, where the
**   debugger finds it. No magic: core 0 jumps to 0x20000000, as before the flash.
**
** Core 1: what the RP2350's bootrom does on its core 1, as Escapement's OSLaunchCore1
** expects it (Escapement_Core1.c). It empties the FIFO from core 0, sends a 0 to
** announce itself, then echoes each word core 0 sends. The words must come as 0, 0, 1,
** then any three: the vector table, the stack pointer and the entry point. A 0 also
** empties the FIFO from core 0 first. A word out of that sequence starts it again, a 0
** counted as its first; core 0 starts again too, on an echo it did not send. Then mtvec
** takes the vector table (bit 0 set: vectored), sp the stack pointer, and the core jumps
** to the entry point. It waits in h3.block, woken by core 0's h3.unblock, and follows
** each word it sends with h3.unblock, as the Hazard3's SEV.
**
** make -C fpga rom assembles it into rom.vh, which soc_rom.v includes.
*/

    .equ GPIO_IN,    0x004
    .equ WATCHDOG,   0x400d8000
    .equ QMI,        0x400d0000
    .equ IMAGE,      0x10400000
    .equ SRAM,       0x20000000
    .equ MAGIC,      0x42435345     /* "ESCB" */
    .equ BOOT_MAGIC, 0xb007c0d3

    .section .text
    .global _start
_start:
    csrr t0, mhartid
    bnez t0, core1

    li   s0, 0xd0000000             /* SIO */
    lw   t0, GPIO_IN(s0)
    andi t0, t0, 0x400              /* FIRE1 */
    bnez t0, sram

    li   s0, WATCHDOG
    li   t1, BOOT_MAGIC
    lw   t0, 0x1c(s0)               /* SCRATCH4 */
    bne  t0, t1, flash
    lw   t0, 0x28(s0)               /* SCRATCH7 */
    bne  t0, t1, flash
    lw   t0, 0x24(s0)               /* SCRATCH6, the type */
    li   t1, 3
    bne  t0, t1, flash
    lw   t0, 0x14(s0)               /* SCRATCH2 */
    jr   t0

flash:
    li   s0, QMI
    li   s1, 0x100000
1:  li   t0, 5                      /* DIRECT_CSR: EN, ASSERT_CS0N */
    sw   t0, 0(s0)
    li   t0, 0x100005               /* DIRECT_TX: NOPUSH, RDSR */
    sw   t0, 4(s0)
    sw   zero, 4(s0)                /* its status */
2:  lw   t0, 0(s0)
    andi t0, t0, 2                  /* BUSY */
    bnez t0, 2b
    lw   t1, 8(s0)                  /* DIRECT_RX */
    sw   zero, 0(s0)
    andi t1, t1, 1                  /* WIP */
    beqz t1, 3f
    addi s1, s1, -1
    bnez s1, 1b
    j    fail

3:  li   s0, IMAGE
    lw   t0, 0(s0)
    li   t1, MAGIC
    bne  t0, t1, sram
    lw   s1, 4(s0)                  /* the size */
    lw   s2, 8(s0)                  /* the entry point */
    lw   s3, 12(s0)                 /* the sum */
    addi t0, s1, -1
    li   t1, 0x10000
    bgeu t0, t1, fail
    andi t0, s1, 3
    bnez t0, fail
    addi s0, s0, 16
    li   a0, SRAM
    add  a1, a0, s1
    li   a2, 2166136261
    li   a3, 16777619
    xor  a2, a2, s1
    mul  a2, a2, a3
    xor  a2, a2, s2
    mul  a2, a2, a3
4:  lw   t0, 0(s0)
    sw   t0, 0(a0)
    xor  a2, a2, t0
    mul  a2, a2, a3
    addi s0, s0, 4
    addi a0, a0, 4
    bltu a0, a1, 4b
    bne  a2, s3, fail
    fence.i
    jr   s2

sram:
    li   t0, SRAM
    jr   t0

fail:
    j    fail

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

core1:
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
