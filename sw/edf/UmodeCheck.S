/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The core's side of U-mode (docs/umode.md, step 1): MWINDOWS.KEEP, the ecall from
** U-mode that moves no window, the windows' overflow bit, and Xh3irq's context, which
** an mret with KEEP leaves alone. Each check sets a bit of Failed if it does not hold:
**
**   0-3  an mret with KEEP enters U-mode in the handler's window, s0 as the handler
**        left it; the ecall back stays there, a0 and a1 as U-mode left them; the mret
**        cleared KEEP; the code that trapped finds its own s0 again
**   4-5  an mret without KEEP enters U-mode a window down, the trapped code's
**   6-7  KEEP reads back, and a trap's entry clears it
**   8-9  sixteen nested traps wrap the windows and set the overflow bit; a write of 0
**        clears it
**  10-11 an mret with KEEP leaves MEICONTEXT as it was; one without pops its levels
**
** Results: the marker 0x554D4F44, Failed, the traps taken.
**   sim/rp2350/tb-edfw build/UmodeCheck.elf --dump Results 3
*/

#define MWINDOWS   0xbcc
#define MEICONTEXT 0xbe5
#define MPP        0x1800

    .section .bss
    .p2align 2
    .global Results
Results:   .space 12
Step:      .space 4
SavedEpc:  .space 4
Count:     .space 4
Failed:    .space 4

    .text
.option norvc

/* fail BIT: sets the bit of Failed, with t5 and t6. */
.macro fail bit
    la   t5, Failed
    lw   t6, 0(t5)
    bseti t6, t6, \bit
    sw   t6, 0(t5)
.endm

/* expect REG, VALUE, BIT: fail BIT unless REG equals VALUE, with t4. */
.macro expect reg, value, bit
    li   t4, \value
    beq  \reg, t4, 1f
    fail \bit
1:
.endm

    .global main
main:
    la   t0, trap
    csrw mtvec, t0
    /* U-mode reaches the whole SRAM: PMP region 1, NAPOT over 512 KB, RWX. */
    li   t0, (0x20000000 | (0x80000 / 2 - 1)) >> 2
    csrw pmpaddr1, t0
    li   t0, 0x1f << 8
    csrs pmpcfg0, t0
    csrwi MWINDOWS, 1

    /* 0-3: KEEP. */
    li   s0, 0xa0
    li   t0, 1
    call step
    expect s0, 0xa0, 3

    /* 4-5: no KEEP. */
    li   t0, 2
    call step
    expect s0, 0xa0, 5

    /* 6-7: KEEP read back, then cleared by a trap. */
    csrsi MWINDOWS, 2
    csrr t1, MWINDOWS
    andi t1, t1, 2
    expect t1, 2, 6
    li   t0, 3
    call step

    /* 8-9: the overflow. */
    csrwi MWINDOWS, 1
    la   t1, Count
    sw   zero, 0(t1)
    li   t0, 4
    call step
    csrr t1, MWINDOWS
    andi t1, t1, 4
    expect t1, 4, 8
    csrwi MWINDOWS, 1
    csrr t1, MWINDOWS
    andi t1, t1, 4
    expect t1, 0, 9

    /* 10: an mret with KEEP, into M-mode, leaves MEICONTEXT. */
    li   s1, 0x21030001             /* pppreempt 2, ppreempt 1, preempt 3, mreteirq */
    csrw MEICONTEXT, s1
    la   t0, 1f
    csrw mepc, t0
    li   t0, MPP
    csrs mstatus, t0
    csrsi MWINDOWS, 2
    mret
1:  csrr t1, MEICONTEXT
    li   t2, 0xff1f0001
    and  t1, t1, t2
    beq  t1, s1, 2f
    fail 10
2:
    /* 11: one without KEEP pops the levels: preempt from ppreempt. The windows off,
    ** so that this mret, no trap's exit, moves none. */
    csrwi MWINDOWS, 0
    csrw MEICONTEXT, s1
    la   t0, 1f
    csrw mepc, t0
    li   t0, MPP
    csrs mstatus, t0
    mret
1:  csrr t1, MEICONTEXT
    srli t1, t1, 16
    andi t1, t1, 0x1f
    expect t1, 1, 11

    la   t0, Failed
    lw   t1, 0(t0)
    la   t0, Results
    sw   t1, 4(t0)
    la   t2, Count
    lw   t1, 0(t2)
    sw   t1, 8(t0)
    li   t1, 0x554d4f44
    sw   t1, 0(t0)
3:  j    3b

/* step: Step = t0, then an ecall from M-mode, whose handler does the step. */
step:
    la   t1, Step
    sw   t0, 0(t1)
    ecall
    ret

/* U-mode code: s0 and a1 back to the handler, through an ecall. */
ucode:
    mv   a0, s0
    li   a1, 0x55
    ecall
4:  j    4b

    .p2align 2
trap:
    csrr t0, mcause
    la   t1, Step
    lw   t1, 0(t1)
    li   t2, 8
    beq  t0, t2, from_u             /* an ecall from U-mode */
    li   t2, 4
    beq  t1, t2, nest
    /* An ecall from M-mode: the window above the step's. */
    csrr t0, mepc
    addi t0, t0, 4
    la   t2, SavedEpc
    sw   t0, 0(t2)
    li   t2, 3
    beq  t1, t2, keep_cleared
    li   s0, 0xb1
    la   t0, ucode
    csrw mepc, t0
    li   t0, MPP
    csrc mstatus, t0                /* to U-mode */
    li   t2, 1
    bne  t1, t2, 1f
    csrsi MWINDOWS, 2               /* step 1: KEEP */
1:  mret

from_u:
    li   t2, 1
    bne  t1, t2, from_u2
    /* Step 1: in the handler's window still. */
    expect a0, 0xb1, 0
    expect s0, 0xb1, 0
    expect a1, 0x55, 1
    csrr t0, MWINDOWS
    andi t0, t0, 2
    expect t0, 0, 2
    j    back_pop
from_u2:
    /* Step 2: a window down, the step's own. Back to it without a pop. */
    expect a0, 0xa0, 4
    la   t0, SavedEpc
    lw   t0, 0(t0)
    csrw mepc, t0
    li   t0, MPP
    csrs mstatus, t0
    csrsi MWINDOWS, 2
    mret

keep_cleared:
    csrr t0, MWINDOWS
    andi t0, t0, 2
    expect t0, 0, 7
back_pop:
    la   t0, SavedEpc
    lw   t0, 0(t0)
    csrw mepc, t0
    li   t0, MPP
    csrs mstatus, t0
    mret

/* Step 4: each trap takes another ecall until 16 are nested, each keeping its return
** and mstatus, whose MPP the mret above it sets to U, in its own window's s1 and s2. */
nest:
    csrr s1, mepc
    csrr s2, mstatus
    la   t0, Count
    lw   t1, 0(t0)
    addi t1, t1, 1
    sw   t1, 0(t0)
    li   t2, 16
    bge  t1, t2, 1f
    ecall
1:  addi s1, s1, 4
    csrw mepc, s1
    csrw mstatus, s2
    mret
