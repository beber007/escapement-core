/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The entry of an image, the vector table and the handler of Xh3edf (docs/edf.md).
**
** The handler is Escapement's external one (Escapement_RISCV_a.S, v0.2.0-rc1) with the
** scheduler's claim in place of _OSIOHandler: it saves the registers a call does not
** keep, mepc, mstatus and meicontext, takes the interrupt from meinext, which sets the
** level of preemption to the line's, claims the slot (EDFNEXT), and calls its task with
** interrupts enabled, so that a task of an earlier deadline, on the line above,
** preempts it. As the task returns (OSEndTask), the handler ends it
** (EDFDONE) and claims again: a task that now preempts the one below runs at once,
** without leaving and entering again.
*/
#include "edf.h"
#define FRAME 80

    .section .entry, "ax"
    .global _start
_start:
    la   sp, _stack_top
    call main
1:  j    1b

    .text
    .p2align 6
    .global _EDFVectors
_EDFVectors:
.option push
.option norvc
    j    fault                      /* +0x00: exceptions */
    .word 0, 0
    j    fault                      /* +0x0c: machine software interrupt */
    .word 0, 0, 0
    j    overrun                    /* +0x1c: machine timer interrupt, Xh3edf's overruns */
    .word 0, 0, 0
.option pop
external:                           /* +0x2c: machine external interrupt */
#ifdef EDF_WINDOWS
    /* The core gave the handler a window of registers of its own (REGFILE_WINDOWS):
    ** only the trap's CSRs are saved. */
    addi sp, sp, -16
    csrr a0, mepc
    csrr a1, mstatus
    csrr a2, MEICONTEXT
    sw   a0, 0(sp)
    sw   a1, 4(sp)
    sw   a2, 8(sp)
#else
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
    csrr a2, MEICONTEXT
    sw   a0, 64(sp)
    sw   a1, 68(sp)
    sw   a2, 72(sp)
#endif
    csrrsi a0, MEINEXT, 1           /* the line, meicontext's level set to it */
    bltz a0, done
claim:
    csrr a1, EDFNEXT
    bltz a1, done
    la   t0, _EDFTasks
    sh3add t0, a1, t0
    lw   t1, 0(t0)
    lw   a0, 4(t0)
    csrsi mstatus, 8
#ifdef EDF_LEAD
    /* Released EDF_LEAD ticks early: the entry is over, so wait for the arrival, and
    ** the task starts on its tick (docs/edf.md, "Early release"). Interrupts
    ** are on: a task of an earlier deadline arriving meanwhile preempts the wait. */
    csrr t2, EDFSTART
1:  csrr t0, EDFTIME
    sub  t0, t0, t2
    bltz t0, 1b
#endif
    jalr t1
    csrci mstatus, 8
    csrw EDFDONE, zero
    j    claim
done:
#ifdef EDF_WINDOWS
    lw   a0, 0(sp)
    lw   a1, 4(sp)
    lw   a2, 8(sp)
    csrw mepc, a0
    csrw mstatus, a1
    csrw MEICONTEXT, a2
    addi sp, sp, 16
    mret
#else
    lw   a0, 64(sp)
    lw   a1, 68(sp)
    lw   a2, 72(sp)
    csrw mepc, a0
    csrw mstatus, a1
    csrw MEICONTEXT, a2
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
#endif

/* The overruns (edf.c, _EDFOverrun), interrupts off throughout. With windows, the trap
** gave the handler registers of its own; otherwise it saves those a call does not keep. */
overrun:
#ifdef EDF_WINDOWS
    call _EDFOverrun
    mret
#else
    addi sp, sp, -64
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
    call _EDFOverrun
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
    addi sp, sp, 64
    mret
#endif

fault:
    j    fault
