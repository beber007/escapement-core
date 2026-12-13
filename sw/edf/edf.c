/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The kernel of Xh3edf (Escapement.h, docs/edf.md).
*/
#include "Escapement.h"
#include "edf.h"

void (*_OSIdleHook)(void) = NULL;

/* The task of each slot, which the handler calls (edf_a.S). */
EDF_TASK _EDFTasks[EDF_SLOTS];
static UINT32 Slots;
static UINT32 Periodic;   /* a bit a slot */
static BOOL Started;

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

INT32 OSCreateEventTask(void task(void *), INT32 deadline, void *argument)
{
  UINT32 status;
  INT32 slot;
  if (deadline <= 0)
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
  EDF_WRITE(EDFDL, deadline);
  slot = Slots++;
  __asm volatile ("csrw mstatus, %0" :: "r"(status));
  return slot;
}

void OSInitializeSystemClocks(void)
{
}

UINT32 OSGetOverruns(void)
{
  return EDF_READ(EDFOVR);
}

BOOL OSStartMultitasking(void (*f)(void *), void *argument)
{
  UINT32 i, start;
  __asm volatile ("csrw mcountinhibit, zero");   /* mcycle runs, as Escapement's layer */
  __asm volatile ("csrw mtvec, %0" :: "r"((UINT32)_EDFVectors | 1u));
  /* Line d of the scheduler, interrupt EDF_IRQ_BASE + d, at priority d: four a window of
  ** meipra, sixteen a window of meiea. */
  for (i = 0; i < EDF_LEVELS; i += 4) {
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
  #ifdef EDF_TIES_PREEMPT
     EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | 3);   /* as Escapement 0.2 */
  #else
     EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | 1);
  #endif
  Started = TRUE;
  #ifdef EDF_LEAD
     EDF_WRITE(EDFLEAD, EDF_LEAD);   /* the handler waits for the arrival (edf_a.S) */
  #endif
  #ifdef EDF_WINDOWS
     EDF_WRITE(MWINDOWS, 1);   /* the handler saves no register (edf_a.S) */
  #endif
  __asm volatile ("csrs mie, %0" :: "r"(1u << 11));
  __asm volatile ("csrsi mstatus, 8");
  if (f != NULL)
     f(argument);
  while (TRUE) {
     if (_OSIdleHook != NULL)
        _OSIdleHook();
  }
  return TRUE;
}
