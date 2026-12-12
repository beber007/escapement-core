/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The "Sloth floor" (docs/beyond.md, idea 2): a task that is the handler of TIMER0's
** alarm 0, on the Hazard3 as on the RP2350, with no kernel. Its entry is Escapement's
** external handler (Escapement_RISCV_a.S, v0.2.0-rc1) without meicontext: the 16
** registers a call does not keep, mepc and mstatus saved, the interrupt taken from
** meinext and dispatched through a table, as _OSIOHandler does, then restored.
**
** Built and run:
**   riscv64-elf-gcc -march=rv32imac_zicsr_zifencei -mabi=ilp32 -mstrict-align -O2 \
**     -ffreestanding -nostdlib -T sloth.ld sloth.S sloth.c -o sloth.elf
**   ../tb sloth.elf --instances 30
** On the bench on 2026-12-12: 37.7 cycles, 36 to 39, against 480.9 for LatencyPico2 of
** Escapement's v0.2.0-rc1. Of the 32 from the alarm to the task's first instruction,
** 24 are the entry's saves and 6 the dispatch.
*/
#define MEINEXT 0xbe4
#define FRAME   80

    .section .entry, "ax"
    .global _start
_start:
    la   sp, _stack_top
    la   t0, vectors
    ori  t0, t0, 1
    csrw mtvec, t0
    call main
1:  j    1b

    .text
    .p2align 6
vectors:
.option push
.option norvc
    j    fault                      /* +0x00: exceptions */
    .word 0, 0
    j    fault                      /* +0x0c: machine software interrupt */
    .word 0, 0, 0
    j    fault                      /* +0x1c: machine timer interrupt */
    .word 0, 0, 0
.option pop
external:                           /* +0x2c: machine external interrupt */
    addi sp, sp, -FRAME
    sw   ra, 0(sp)
    sw   t0, 4(sp)
    sw   t1, 8(sp)
    sw   t2, 12(sp)
    sw   a0, 16(sp)
    sw   a1, 20(sp)
    sw   a2, 24(sp)
    sw   a3, 28(sp)
    sw   a4, 32(sp)
    sw   a5, 36(sp)
    sw   a6, 40(sp)
    sw   a7, 44(sp)
    sw   t3, 48(sp)
    sw   t4, 52(sp)
    sw   t5, 56(sp)
    sw   t6, 60(sp)
    csrr a0, mepc
    csrr a1, mstatus
    sw   a0, 64(sp)
    sw   a1, 68(sp)
    csrrsi a0, MEINEXT, 1
    bltz a0, done
dispatch:                           /* meinext holds the number shifted by 2 */
    la   t0, handlers
    add  t0, t0, a0
    lw   t0, 0(t0)
    jalr t0
    csrrsi a0, MEINEXT, 1
    bgez a0, dispatch
done:
    lw   a0, 64(sp)
    lw   a1, 68(sp)
    csrw mepc, a0
    csrw mstatus, a1
    lw   ra, 0(sp)
    lw   t0, 4(sp)
    lw   t1, 8(sp)
    lw   t2, 12(sp)
    lw   a0, 16(sp)
    lw   a1, 20(sp)
    lw   a2, 24(sp)
    lw   a3, 28(sp)
    lw   a4, 32(sp)
    lw   a5, 36(sp)
    lw   a6, 40(sp)
    lw   a7, 44(sp)
    lw   t3, 48(sp)
    lw   t4, 52(sp)
    lw   t5, 56(sp)
    lw   t6, 60(sp)
    addi sp, sp, FRAME
    mret

fault:
    j    fault
