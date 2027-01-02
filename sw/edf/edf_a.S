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
**
** With EDF_DEVICES a line below the scheduler's, a device's, calls the handler
** OSSetDeviceHandler gave it, interrupts off, then the handler takes the next line: a
** device's handler releases an event-driven task (OSReleaseTask), which the claim runs
** under the scheduler as any other.
**
** With EDF_MK the scheduler's last line, below all the others, calls _EDFAdmit, with
** interrupts on: any task preempts it (docs/mk-firm.md).
**
** With EDF_UMODE (docs/umode.md), which needs EDF_WINDOWS, a task whose entry has bit 0
** set runs in U-mode, in the window and at the level of the handler that claimed it:
** the handler pushes its trap's CSRs and mscratch on its own stack, enters the task by
** an mret with MWINDOWS.KEEP, and the task's return, an ecall, pops them. In M-mode
** mscratch holds the top of the U-mode stack, in U-mode the M-mode one's.
**
** Escapement's external handler is in turn derived from the pico-sdk's (NOTICE). Its
** original source, of raspberrypi/pico-sdk: src/rp2_common/pico_crt0/crt0_riscv.S,
** isr_riscv_machine_external_irq, under its notice (the file's) and the pico-sdk's
** license text (its LICENSE.TXT):
**
** Copyright (c) 2020 Raspberry Pi (Trading) Ltd.
**
** SPDX-License-Identifier: BSD-3-Clause
**
** Redistribution and use in source and binary forms, with or without modification, are
** permitted provided that the following conditions are met:
**
** 1. Redistributions of source code must retain the above copyright notice, this list
**    of conditions and the following disclaimer.
**
** 2. Redistributions in binary form must reproduce the above copyright notice, this list
**    of conditions and the following disclaimer in the documentation and/or other
**    materials provided with the distribution.
**
** 3. Neither the name of the copyright holder nor the names of its contributors may be
**    used to endorse or promote products derived from this software without specific
**    prior written permission.
**
** THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
** EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
** OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
** SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
** INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
** TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
** BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
** CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY
** WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH
** DAMAGE.
*/
#include "edf.h"
#define FRAME 80
#define MPP_U 0x1800                /* mstatus.MPP: cleared for U-mode */
#define MPIE  0x80
#define MEIE  0x800
#define SIO_BASE 0xd0000000

#if defined(EDF_UMODE) && !defined(EDF_WINDOWS)
#error "EDF_UMODE needs EDF_WINDOWS: a U-mode task runs in its handler's window"
#endif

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
#ifdef EDF_UMODE
    j    exception                  /* +0x00: exceptions */
#else
    j    fault                      /* +0x00: exceptions */
#endif
    .word 0, 0
    j    fault                      /* +0x0c: machine software interrupt */
    .word 0, 0, 0
    j    overrun                    /* +0x1c: machine timer interrupt, Xh3edf's overruns */
    .word 0, 0, 0
.option pop
external:                           /* +0x2c: machine external interrupt */
#ifdef EDF_WINDOWS
    /* The core gave the handler a window of registers of its own (REGFILE_WINDOWS):
    ** the trap's CSRs are kept in its s0 to s2, which the tasks it calls keep, and a
    ** trap above it takes another window. */
    csrr s0, mepc
    csrr s1, mstatus
    csrr s2, MEICONTEXT
#ifdef EDF_UMODE
    bexti t0, s1, 11                /* from U-mode: the M-mode stack, out of line so */
    beqz t0, enter_u                /* that from M-mode no branch is taken */
entered:
#endif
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
next:
    csrrsi a0, MEINEXT, 1           /* the line, meicontext's level set to it */
    bltz a0, done
#ifdef EDF_MK
    li   t0, EDF_ADMIT_LINE << 2
    beq  a0, t0, admit
#endif
#ifdef EDF_DEVICES
    srli t0, a0, 2
    li   t1, EDF_IRQ_BASE
    bgeu t0, t1, claim
    la   t1, _EDFDevices
    sh2add t1, t0, t1
    lw   t1, 0(t1)
    jalr t1
    j    next
#endif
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
#ifdef EDF_UMODE
    andi t2, t1, 1
    bnez t2, ulaunch
#endif
    jalr t1
    csrci mstatus, 8
    csrw EDFDONE, zero
    j    claim
#ifdef EDF_MK
admit:                              /* an optional instance waits: edf.c, _EDFAdmit */
    li   t0, EDFOPT_ENTER
    csrw EDFOPT, t0
    csrsi mstatus, 8
    call _EDFAdmit                  /* returns with interrupts off */
    li   t0, EDFOPT_LEAVE
    csrw EDFOPT, t0                 /* and no claim: the task admitted takes its own trap */
#endif
done:
#ifdef EDF_WINDOWS
    csrw mepc, s0
    csrw mstatus, s1
    csrw MEICONTEXT, s2
#ifdef EDF_UMODE
    bexti t0, s1, 11                /* back to U-mode: its stack */
    beqz t0, leave_u
#endif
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
#if defined(EDF_UMODE)
    /* _EDFOverrun says whether the U-mode task it came in ends, its budget spent: it
    ** goes to its stub, interrupts on again. */
    csrr s1, mstatus
    bexti s0, s1, 11
    bnez s0, 1f
    csrrw sp, mscratch, sp
1:  seqz a0, s0
    call _EDFOverrun
    beqz a0, 2f
    la   t0, _EDFUserEnd
    csrw mepc, t0
    li   t0, MPIE
    csrs mstatus, t0
    li   t0, MEIE
    csrs mie, t0
2:  bnez s0, 3f
    csrrw sp, mscratch, sp
3:  mret
#elif defined(EDF_WINDOWS)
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

#ifdef EDF_UMODE
enter_u:
    csrrw sp, mscratch, sp
    j    entered
leave_u:
    csrrw sp, mscratch, sp
    mret

/* ulaunch: The task in t1, bit 0 set, its argument in a0. The handler's s0 to s2 and
** mscratch go on the M-mode stack, which the task's return pops; the task starts on
** the U-mode stack where the code under it left it, and returns to _EDFUserEnd. */
ulaunch:
    csrci mstatus, 8
    addi sp, sp, -16
    sw   s0, 0(sp)
    sw   s1, 4(sp)
    sw   s2, 8(sp)
    csrr t2, mscratch
    sw   t2, 12(sp)
    andi t1, t1, -2
    csrw mepc, t1
    li   t0, MPP_U
    csrc mstatus, t0
    li   t0, MPIE
    csrs mstatus, t0
    la   ra, _EDFUserEnd
    csrrw sp, mscratch, sp
    csrsi MWINDOWS, 2               /* KEEP: the mret is no trap's exit */
    mret

/* exception: An ecall from U-mode runs in its caller's window and level; it changes a0,
** t0 and t1 (edf.h, EDF_USER_CALL). Any other exception came with a window of its own. */
exception:
    csrr t0, mcause
    addi t0, t0, -8
    bnez t0, ufault
    beqz a0, uend
    li   t0, MEIE
    addi t1, a0, -1
    beqz t1, 1f
    addi t1, a0, -2
    beqz t1, 2f
    addi t1, a0, -3
    beqz t1, 4f
    li   a0, -1                     /* no such call */
    j    3f
4:  li   t0, SIO_BASE               /* 3: the pins (edf.h, EDFUserPins) */
    bnez a1, 5f
    lw   a0, 4(t0)                  /* GPIO_IN */
    j    3f
5:  andi a0, a1, 7                  /* a1: OUT_SET, OUT_CLR, OUT_XOR, OE_SET or OE_CLR */
    bnez a0, 7f
    addi t1, a1, -0x18              /* 0x18, 0x20, 0x28 */
    sltiu a0, t1, 0x11
    bnez a0, 6f
    addi t1, a1, -0x38              /* 0x38, 0x40 */
    sltiu a0, t1, 0x09
    bnez a0, 6f
7:  li   a0, -1
    j    3f
6:  add  t0, t0, a1
    sw   a2, 0(t0)
    li   a0, 0
    j    3f
1:  csrrc a0, mie, t0               /* 1: mask the external interrupts */
    and  a0, a0, t0
    j    3f
2:  csrs mie, t0                    /* 2: unmask them */
    li   a0, 0
3:  csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
    csrsi MWINDOWS, 2
    mret

/* uend: Call 0, a U-mode task's end: its frame popped, as the return of an M-mode
** task, and the next claimed. At depth 0, the code under the tasks has no frame: a
** fault. */
uend:
    csrr t0, EDFDONE
    andi t0, t0, 31
    beqz t0, uend_bad
    csrrw sp, mscratch, sp
    lw   s0, 0(sp)
    lw   s1, 4(sp)
    lw   s2, 8(sp)
    lw   t0, 12(sp)
    csrw mscratch, t0
    addi sp, sp, 16
    li   t0, MEIE
    csrs mie, t0
    csrw EDFDONE, zero
    j    claim
uend_bad:
    li   t0, 8
    li   s3, 1                      /* no window was pushed: KEEP on the way out */
    j    urecord

/* ufault: A fault from U-mode, recorded in EDFUserFault, then told to EDFUserFaultHook
** if set, in M-mode on its stack; the task goes to its stub, _EDFUserEnd, the code
** under the tasks to EDFUserStub. A fault in a stub, or with none, stops the core. A
** fault from M-mode stops it too. */
ufault:
    csrr t0, mstatus
    bexti t0, t0, 11
    bnez t0, fault
    csrr t0, mcause
    li   s3, 0
urecord:
    csrr t1, mepc
    la   t2, EDFUserFault
    lw   a0, 0(t2)
    addi a0, a0, 1
    sw   a0, 0(t2)
    sw   t0, 4(t2)
    sw   t1, 8(t2)
    csrr t0, EDFDONE
    sw   t0, 12(t2)
    lw   a2, EDFUserFaultHook
    beqz a2, 1f
    mv   a0, t0
    csrrw sp, mscratch, sp
    jalr a2
    csrrw sp, mscratch, sp
    csrr t1, mepc
    csrr t0, EDFDONE
1:  la   a1, _EDFUserEnd
    andi t0, t0, 31
    bnez t0, 1f
    lw   a1, EDFUserStub
    beqz a1, fault
1:  sub  t0, t1, a1
    sltiu t0, t0, 8
    bnez t0, fault
    csrw mepc, a1
    li   t0, MPIE
    csrs mstatus, t0
    li   t0, MEIE
    csrs mie, t0
    beqz s3, 2f
    csrsi MWINDOWS, 2
2:  mret

/* _EDFUserEnd: Where a U-mode task returns, and its stub: call 0. */
    .p2align 2
    .global _EDFUserEnd
_EDFUserEnd:
    li   a0, 0
    ecall
    j    _EDFUserEnd

/* EDFEnterUser: The code under the tasks goes on in U-mode, at depth 0 and in window 0,
** in entry (a0) with its argument (a1), on the U-mode stack; it must not return. */
    .global EDFEnterUser
EDFEnterUser:
    csrci mstatus, 8
    csrw mepc, a0
    mv   a0, a1
    li   t0, MPP_U
    csrc mstatus, t0
    li   t0, MPIE
    csrs mstatus, t0
    la   ra, _EDFUserEnd
    csrrw sp, mscratch, sp
    csrsi MWINDOWS, 2
    mret

    .section .bss
    .p2align 2
    .global EDFUserFault
    .global EDFUserStub
    .global EDFUserFaultHook
EDFUserFault: .space 16             /* count, mcause, mepc, EDFDONE: edf.h */
EDFUserStub:  .space 4
EDFUserFaultHook: .space 4
#endif
