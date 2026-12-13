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

extern void _EDFVectors(void);

BOOL OSCreateTask(void task(void *), UINT16 periodCycles, INT32 periodOffset,
                  INT32 deadline, void *argument)
{
  UINT32 period = ((UINT32)periodCycles << 30) + (UINT32)periodOffset;
  if (Slots >= EDF_SLOTS || periodCycles > 1 || period == 0 || period >= 1u << 31
      || deadline <= 0 || (UINT32)deadline > period)
     return FALSE;
  _EDFTasks[Slots].Entry = task;
  _EDFTasks[Slots].Argument = argument;
  EDF_WRITE(EDFSEL, Slots);
  EDF_WRITE(EDFPER, period);
  EDF_WRITE(EDFDL, deadline);
  Periodic |= 1u << Slots;
  Slots += 1;
  return TRUE;
}

INT32 OSCreateEventTask(void task(void *), INT32 deadline, void *argument)
{
  if (Slots >= EDF_SLOTS || deadline <= 0)
     return -1;
  _EDFTasks[Slots].Entry = task;
  _EDFTasks[Slots].Argument = argument;
  EDF_WRITE(EDFSEL, Slots);
  EDF_WRITE(EDFPER, 0);
  EDF_WRITE(EDFDL, deadline);
  Slots += 1;
  return Slots - 1;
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
  EDF_WRITE(EDFCTRL, (EDF_TICK_CYCLES - 1) << 16 | 1);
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
