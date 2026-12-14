/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Budgets (Escapement.h, docs/edf.md "Budgets"), checked by tools/check_budget.py.
**
** Task 0, of period 2000 ticks and no budget, spins the same loop each instance, and
** the others preempt it a varying number of times: the cycles the core counts for it
** must stay the same within a few, its preemptions left out. Task 1, of period 70,
** preempts all and is preempted by none: its count must be the cycles from its first
** instruction to its last, within a few, which with EDF_LEAD leaves out the wait for
** its arrival. Task 2, of budget 100 ticks, runs 250 at its third instance, and the
** event-driven task 3, which task 1 releases, of budget 10, runs 30 at its sixth: each
** calls the budget hook once, which reads the count past the budget by a few cycles,
** those of the task until the core takes the interrupt. Task 2's fourth instance sets
** its budget to 20 ticks as it runs 50: only the fifth, which runs 50 too, goes past,
** and sets it back to 100.
** OSGetMaxCycles gives the longest instance of each.
**
**   sim/rp2350/tb-edf build/CheckBudget.elf --cycles 1500000 --dump Used0 4 \
**     --dump Preempted0 4 --dump Used1 40 --dump Elapsed1 40 --dump HookArgument 4 \
**     --dump HookRun 4 --dump MaxCycles 4 --symbol HookCalls --symbol BudgetOverruns \
**     --symbol Overruns --symbol Instances0 --symbol Instances1 --symbol CheckConfig \
**     | tools/check_budget.py
*/
#include "Escapement.h"
#include "edf.h"

#define N0 4
#define N1 40
#define HOOKS 4

#ifndef EDF_LEAD
#define EDF_LEAD 0
#endif
volatile UINT32 CheckConfig = EDF_LEAD | (UINT32)EDF_TICK_CYCLES << 16;

volatile UINT32 Used0[N0], Preempted0[N0], Instances0;
volatile UINT32 Used1[N1], Elapsed1[N1], Instances1;
volatile UINT32 HookArgument[HOOKS], HookRun[HOOKS], HookCalls;
volatile UINT32 MaxCycles[4], BudgetOverruns, Overruns;
static volatile UINT32 Starts;   /* instances of the tasks above task 0 begun */
static INT32 EventSlot;

static inline UINT32 Cycle(void)
{
  UINT32 v;
  __asm volatile ("csrr %0, mcycle" : "=r"(v));
  return v;
}

/* Spin: About a tick's cycles for each tick, the same loop each time. */
static void Spin(UINT32 ticks)
{
  for (volatile UINT32 i = 0; i < ticks * EDF_TICK_CYCLES / 7; i++)
     ;
}

static UINT8 Hook(void *argument)
{
  UINT32 n = HookCalls;
  if (n < HOOKS) {
     HookArgument[n] = (UINT32)(UINTPTR)argument;
     HookRun[n] = OSGetTaskCycles((INT32)(UINTPTR)argument);
  }
  HookCalls = n + 1;
  return OS_OVERRUN_CONTINUE;
}

static void Task0(void *argument)
{
  UINT32 k = Instances0, starts = Starts, i;
  (void)argument;
  Spin(300);
  if (k < N0) {
     Used0[k] = OSGetCycles();
     Preempted0[k] = Starts - starts;
  }
  Instances0 = k + 1;
  if (k == N0 - 1) {
     for (i = 0; i < 4; i++)
        MaxCycles[i] = OSGetMaxCycles(i);
     BudgetOverruns = OSGetBudgetOverruns();
     Overruns = OSGetOverruns();
  }
  OSEndTask();
}

static void Task1(void *argument)
{
  UINT32 start = Cycle(), k = Instances1;
  (void)argument;
  Starts += 1;
  Spin(5);
  OSReleaseTask(EventSlot);
  if (k < N1) {
     Used1[k] = OSGetCycles();
     Elapsed1[k] = Cycle() - start;
  }
  Instances1 = k + 1;
  OSEndTask();
}

static void Task2(void *argument)
{
  static UINT32 k;
  (void)argument;
  Starts += 1;
  if (k == 3)
     OSSetBudget(2, 20);    /* for the next instance: this one keeps 100 */
  Spin(k == 2 ? 250 : 50);
  if (k == 4)
     OSSetBudget(2, 100);
  k += 1;
  OSEndTask();
}

static void Task3(void *argument)
{
  static UINT32 k;
  (void)argument;
  Starts += 1;
  Spin(k == 5 ? 30 : 3);
  k += 1;
  OSEndTask();
}

int main(void)
{
  OSCreateTask(Task0, 0, 2000, 2000, (void *)0);
  OSCreateTask(Task1, 0, 70, 70, (void *)1);
  OSCreateTask(Task2, 0, 1000, 1000, (void *)2);
  EventSlot = OSCreateEventTask(Task3, 200, (void *)3);
  OSSetBudget(2, 100);
  OSSetBudget(EventSlot, 10);
  OSSetBudgetHook(Hook);
  return OSStartMultitasking(NULL, NULL);
}
