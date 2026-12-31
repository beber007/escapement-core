/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The kernel of Xh3edf (kernel.h, docs/edf.md).
*/
#include "kernel.h"
#include "edf.h"

void (*_OSIdleHook)(void) = NULL;

/* The task of each slot, which the handler calls (edf_a.S). */
EDF_TASK _EDFTasks[EDF_SLOTS];
static UINT32 Slots;
static UINT32 Periodic;   /* a bit a slot */
static BOOL Started;
static UINT8 (*volatile OverrunHook)(void *argument);
static volatile UINT32 TotalOverruns;
static volatile UINT32 TaskOverruns[EDF_SLOTS];
static UINT8 (*volatile BudgetHook)(void *argument);
static volatile UINT32 BudgetOverruns;

extern void _EDFVectors(void);

BOOL OSCreateTask(void task(void *), UINT16 periodCycles, INT32 periodOffset,
                  INT32 deadline, void *argument)
{
  UINT32 period = ((UINT32)periodCycles << 30) + (UINT32)periodOffset;
  UINT32 status;
  if (periodCycles > 1 || period == 0 || period >= 1u << 31
      || deadline <= 0 || (UINT32)deadline > period)
     return FALSE;
  /* EDFSEL and Slots are shared: a task that preempts this one may create one too. */
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status));
  if (Slots >= EDF_SLOTS) {
     __asm volatile ("csrw mstatus, %0" :: "r"(status));
     return FALSE;
  }
  _EDFTasks[Slots].Entry = task;
  _EDFTasks[Slots].Argument = argument;
  EDF_WRITE(EDFSEL, Slots);
  EDF_WRITE(EDFPER, period);
  EDF_WRITE(EDFDL, deadline);
  if (Started) {
     /* The time base runs: the first arrival on the next tick. */
     EDF_WRITE(EDFARR, EDF_READ(EDFTIME) + 1);
     EDF_WRITE(EDFCFG, 1);
  }
  Periodic |= 1u << Slots;
  Slots += 1;
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return TRUE;
}

INT32 OSCreateEventTask(void task(void *), INT32 workLoad, void *argument)
{
  UINT32 status;
  INT32 slot;
  if (workLoad <= 0)
     return -1;
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status));
  if (Slots >= EDF_SLOTS) {
     __asm volatile ("csrw mstatus, %0" :: "r"(status));
     return -1;
  }
  _EDFTasks[Slots].Entry = task;
  _EDFTasks[Slots].Argument = argument;
  EDF_WRITE(EDFSEL, Slots);
  EDF_WRITE(EDFPER, 0);
  EDF_WRITE(EDFDL, workLoad);
  #ifdef EDF_DM
     /* The unit orders a slot as it is released, and this one may be before the start. */
     if (!Started)
        EDF_WRITE(EDFCTRL, 8);
  #endif
  slot = Slots++;
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return slot;
}

void OSInitializeSystemClocks(void)
{
}

void OSSetOverrunHook(UINT8 (*hook)(void *argument))
{
  OverrunHook = hook;
}

#ifdef EDF_DEVICES
void (*_EDFDevices[EDF_IRQ_BASE])(void);   /* edf_a.S: the handler of each device's line */
#endif

BOOL OSSetDeviceHandler(UINT32 line, void handler(void))
{
#ifdef EDF_DEVICES
  UINT32 window;
  if (line >= EDF_IRQ_BASE)
     return FALSE;
  _EDFDevices[line] = handler;
  /* meipra and meiea are read and written a window at a time: the window's index in
  ** bits 4:0, its 16 bits of value in 31:16. */
  __asm volatile ("csrrs %0, 0xbe3, %1" : "=r"(window) : "r"(line / 4));
  window = (window >> 16 & ~(0xfu << 4 * (line % 4))) | 0xfu << 4 * (line % 4);
  __asm volatile ("csrw 0xbe3, %0" :: "r"(window << 16 | line / 4));
  __asm volatile ("csrs 0xbe0, %0" :: "r"(1u << (16 + line % 16) | line / 16));
  return TRUE;
#else
  (void)line; (void)handler;
  return FALSE;
#endif
}

UINT32 OSGetOverruns(void)
{
  return TotalOverruns;
}

UINT32 OSGetTaskOverruns(void)
{
  UINT32 done = EDF_READ(EDFDONE);   /* the depth in 4:0, the slot on top in 11:8 */
  UINT32 slot = done >> 8 & 15;
  if ((done & 31) == 0 || !(Periodic & 1u << slot))
     return 0;
  return TaskOverruns[slot];
}

BOOL OSSetBudget(INT32 slot, UINT32 ticks)
{
  UINT32 status, most;
  BOOL fits;
  if (slot < 0 || (UINT32)slot >= Slots)
     return FALSE;
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status));
  EDF_WRITE(EDFSEL, slot);
  /* The most the core's counts hold: all ones, read back at their width. */
  EDF_WRITE(EDFBUD, 0xFFFFFFFFu);
  most = EDF_READ(EDFBUD);
  fits = ticks <= most / EDF_TICK_CYCLES;
  EDF_WRITE(EDFBUD, fits ? ticks * EDF_TICK_CYCLES : 0);
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return fits;
}

void OSSetBudgetHook(UINT8 (*hook)(void *argument))
{
  BudgetHook = hook;
}

UINT32 OSGetBudgetOverruns(void)
{
  return BudgetOverruns;
}

UINT32 OSGetMaxCycles(INT32 slot)
{
  UINT32 status, v;
  if (slot < 0 || (UINT32)slot >= Slots)
     return 0;
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status));
  EDF_WRITE(EDFSEL, slot);
  v = EDF_READ(EDFMAX);
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return v;
}

UINT32 OSGetTaskCycles(INT32 slot)
{
  UINT32 status, v;
  if (slot < 0 || (UINT32)slot >= Slots)
     return 0;
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status));
  EDF_WRITE(EDFSEL, slot);
  v = EDF_READ(EDFUSED);
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return v;
}

/* _EDFOverrun: The handler of the core's timer interrupt, which EDFOVR raises (edf_a.S),
** interrupts off: budgets in 31:16, then overruns in 15:0. Each bit is cleared before
** its hook is called: an overrun meanwhile raises the interrupt again.
**
** With EDF_UMODE, it returns whether the U-mode task the interrupt came in must end:
** its budget is spent. A task's budget is charged only at its own level, so the
** interrupt comes in the task itself, or, held while the task was in a system call,
** at once after it. Its hook is called all the same; the task ends whatever it says. */
#ifdef EDF_UMODE
UINT32 _EDFOverrun(UINT32 fromUser)
#else
void _EDFOverrun(void)
#endif
{
  UINT32 bits = EDF_READ(EDFOVR);
  UINT32 budget = bits >> 16, slot;
  #ifdef EDF_UMODE
     UINT32 done = EDF_READ(EDFDONE), end = 0;
  #endif
  EDF_WRITE(EDFOVR, bits);
  for (slot = 0; budget != 0; slot++, budget >>= 1) {
     UINT8 (*hook)(void *) = BudgetHook;
     if (!(budget & 1))
        continue;
     BudgetOverruns += 1;
     #ifdef EDF_UMODE
        if (fromUser && (done & 31) != 0 && (done >> 8 & 15) == slot
            && ((UINT32)_EDFTasks[slot].Entry & 1)) {
           end = 1;
           if (hook != NULL)
              (void)hook(_EDFTasks[slot].Argument);
           continue;
        }
     #endif
     if (hook != NULL && hook(_EDFTasks[slot].Argument) != OS_OVERRUN_CONTINUE)
        while (TRUE)
           ;
  }
  bits &= 0xFFFF;
  for (slot = 0; bits != 0; slot++, bits >>= 1) {
     UINT8 (*hook)(void *) = OverrunHook;
     if (!(bits & 1))
        continue;
     TotalOverruns += 1;
     TaskOverruns[slot] += 1;
     if (hook == NULL || hook(_EDFTasks[slot].Argument) != OS_OVERRUN_CONTINUE)
        while (TRUE)
           ;
  }
  #ifdef EDF_UMODE
     return end;
  #endif
}

#ifdef EDF_UMODE
void EDFSetUserStack(void *top)
{
  __asm volatile ("csrw mscratch, %0" :: "r"(top));
}
#endif

BOOL OSStartMultitasking(void (*f)(void *), void *argument)
{
  UINT32 i, start;
  #ifdef EDF_DM
     EDF_WRITE(EDFCTRL, 8);
     if (!(EDF_READ(EDFCTRL) & 8))
        return FALSE;   /* a unit without EDF_DM, which would run EDF */
  #endif
  __asm volatile ("csrw mcountinhibit, zero");   /* mcycle runs, as Escapement's layer */
  __asm volatile ("csrw mtvec, %0" :: "r"((UINT32)_EDFVectors | 1u));
  /* Line d of the scheduler, interrupt EDF_IRQ_BASE + d, at priority d: four a window of
  ** meipra, sixteen a window of meiea. */
  for (i = 0; i < 16; i += 4) {
     UINT32 prio = i | (i + 1) << 4 | (i + 2) << 8 | (i + 3) << 12;
     __asm volatile ("csrw 0xbe3, %0" :: "r"(prio << 16 | (EDF_IRQ_BASE + i) / 4));
  }
  __asm volatile ("csrw 0xbe0, %0" :: "r"(0xffffu << 16 | EDF_IRQ_BASE / 16));
  EDF_WRITE(EDFTIME, 0);
  start = EDF_START_LEAD;
  for (i = 0; i < Slots; i++)
     if (Periodic & 1u << i) {
        EDF_WRITE(EDFSEL, i);
        EDF_WRITE(EDFARR, start);
        EDF_WRITE(EDFCFG, 1);
     }
  #ifdef EDF_UMODE
     #define EDF_CTRL_UTIME 4   /* U-mode reads the time (docs/umode.md) */
  #else
     #define EDF_CTRL_UTIME 0
  #endif
  #if defined EDF_DM
     /* The relative deadline is the priority, the lower slot first among equals. */
     EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | EDF_CTRL_UTIME | 9);
  #elif defined EDF_TIES_STRICT
     EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | EDF_CTRL_UTIME | 1);
  #else
     /* ties preempt, as Escapement */
     EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | EDF_CTRL_UTIME | 3);
  #endif
  Started = TRUE;
  #ifdef EDF_LEAD
     EDF_WRITE(EDFLEAD, EDF_LEAD);   /* the handler waits for the arrival (edf_a.S) */
  #endif
  #ifdef EDF_WINDOWS
     EDF_WRITE(MWINDOWS, 1);   /* the handler saves no register (edf_a.S) */
  #endif
  /* The scheduler's lines (MEIE), and its overruns on the timer interrupt (MTIE). */
  __asm volatile ("csrs mie, %0" :: "r"(1u << 11 | 1u << 7));
  __asm volatile ("csrsi mstatus, 8");
  if (f != NULL)
     f(argument);
  while (TRUE) {
     if (_OSIdleHook != NULL)
        _OSIdleHook();
  }
  return TRUE;
}
