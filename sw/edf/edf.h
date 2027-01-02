/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** What the kernel of Xh3edf and its handler share (edf.c, edf_a.S): the core's
** configuration (sim/rp2350/config_rp2350.vh with ESCAPEMENT_EDF) and its CSRs
** (hazard3/hdl/hazard3_csr_addr.vh).
*/
#ifndef EDF_H
#define EDF_H

#define EDF_SLOTS       8
#define EDF_IRQ_BASE    64
#ifndef EDF_TICK_CYCLES
#define EDF_TICK_CYCLES 150    /* a microsecond at the RP2350's 150 MHz */
#endif
#define EDF_START_LEAD  20     /* ticks from the start to the first arrivals */

#define EDFCTRL 0xbc0
#define EDFTIME 0xbc1
#define EDFSEL  0xbc2
#define EDFARR  0xbc3
#define EDFPER  0xbc4
#define EDFDL   0xbc5
#define EDFABS  0xbc6
#define EDFCFG  0xbc7
#define EDFOVR  0xbc8
#define EDFNEXT 0xbc9
#define EDFDONE 0xbca
#define EDFREL  0xbcb
#define MWINDOWS 0xbcc
#define EDFLEAD 0xbcd
#define EDFPHASE 0xbce
#define EDFSTART 0xbcf
#define EDFBUD  0xbd4
#define EDFUSED 0xbd5
#define EDFMAX  0xbd6
#define EDFRUN  0xbd7
#define EDFMK   0xbd8
#define EDFOPT  0xbd9
#define EDFSRV  0xbda
#define EDFOPT_TRY   0x10      /* or'ed with the slot */
#define EDFOPT_ADMIT 0x20
#define EDFOPT_DROP  0x30
#define EDFOPT_ENTER 0x40
#define EDFOPT_LEAVE 0x80
#define EDF_ADMIT_LINE (EDF_IRQ_BASE + 15)
#define MEINEXT    0xbe4
#define MEICONTEXT 0xbe5

#ifndef __ASSEMBLER__
#define EDF_STR(x) #x
#define EDF_XSTR(x) EDF_STR(x)
#define EDF_WRITE(csr, v) __asm volatile ("csrw " EDF_XSTR(csr) ", %0" :: "r"((UINT32)(v)))
#define EDF_READ(csr) __extension__ ({ UINT32 v_; \
           __asm volatile ("csrr %0, " EDF_XSTR(csr) : "=r"(v_)); v_; })

typedef struct {
  void (*Entry)(void *);
  void *Argument;
} EDF_TASK;

#ifdef EDF_UMODE
/* U-mode (docs/umode.md, edf_a.S). EDF_USER_TASK: a task to give OSCreateTask or
** OSCreateEventTask that runs in U-mode. EDFSetUserStack: the U-mode stack's top, set
** before OSStartMultitasking. EDFEnterUser: the code under the tasks goes on in
** U-mode, in entry, and never comes back. EDFUserStub: where that code goes after a
** fault, in U-mode; a task goes to its end. EDFUserFault: the last fault from U-mode. */
#define EDF_USER_TASK(task) ((void (*)(void *))((UINT32)(task) | 1u))
void EDFSetUserStack(void *top);
void EDFEnterUser(void (*entry)(void *), void *argument) __attribute__((noreturn));
extern void (*EDFUserStub)(void);
/* EDFUserFaultHook: Called at each fault from U-mode, in M-mode, interrupts off, with
** EDFDONE as the fault found it, before the code goes to its stub. */
extern void (*EDFUserFaultHook)(UINT32 done);
extern volatile struct {
  UINT32 Count, Cause, Pc, Done;   /* Done: EDFDONE's depth in 4:0, slot on top in 11:8 */
} EDFUserFault;

/* The system calls, from U-mode: EDFUserMask holds the external interrupts and says
** whether they were on; EDFUserUnmask lets them in again. The timer's interrupt, which
** ends a task over its budget, is never held. */
#define EDF_USER_CALL(n) __extension__ ({ register UINT32 a0_ __asm__("a0") = (n); \
           __asm volatile ("ecall" : "+r"(a0_) :: "t0", "t1", "memory"); a0_; })
#define EDFUserMask()   EDF_USER_CALL(1)
#define EDFUserUnmask() ((void)EDF_USER_CALL(2))
/* EDFUserPins: The pins, which the PMP keeps from U-mode: with a 0 register, returns
** SIO's GPIO_IN; else writes value to that register of SIO, one of GPIO_OUT_SET (0x18),
** _CLR (0x20), _XOR (0x28), GPIO_OE_SET (0x38) and _CLR (0x40), and returns 0, or -1
** for another. */
#define EDFUserPins(reg, value) __extension__ ({ register UINT32 a0_ __asm__("a0") = 3; \
           register UINT32 a1_ __asm__("a1") = (reg); \
           register UINT32 a2_ __asm__("a2") = (value); \
           __asm volatile ("ecall" : "+r"(a0_) : "r"(a1_), "r"(a2_) : "t0", "t1", "memory"); \
           a0_; })
#endif
#endif

#endif
