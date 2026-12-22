/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Overruns, as Escapement's hard kernel handles them (EscapementHard.h, "OVERRUNS"),
** checked by tools/check_overrun.py. Task 0, of period 100 ticks, runs its second
** instance for 250 ticks: the arrivals 100 and 200 ticks after its own find it active.
** Each overrun is counted and the hook called, the release skipped, and the instance
** keeps its arrival and so its deadline; the next instance arrives 300 ticks after it.
** Task 1, of period 1000, runs once meanwhile, unaffected. With CHECK_STOP the hook
** returns OS_OVERRUN_STOP, and the system stops at the first overrun.
**
**   sim/rp2350/tb-edf build/CheckOverrun.elf --cycles 200000 --dump Starts 8 \
**     --dump Arrivals 8 --symbol Instances --symbol Ends --symbol HookCalls \
**     --symbol HookArgument --symbol HookTime --symbol Overruns --symbol TaskOverruns \
**     --symbol KeptArrival --symbol Progress --symbol OtherRuns --symbol CheckStop \
**     | tools/check_overrun.py
*/
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
#include <Escapement.h>   /* Escapement's, not the one beside this file */
#include "target.h"
#else
#include "Escapement.h"
#include "edf.h"
#endif

#define INSTANCES 8

#ifdef CHECK_STOP
volatile UINT32 CheckStop = 1;
#else
volatile UINT32 CheckStop = 0;
#endif

volatile UINT32 Starts[INSTANCES];     /* EDFTIME at each instance's start */
volatile UINT32 Arrivals[INSTANCES];   /* EDFSTART, its arrival */
volatile UINT32 Instances, Ends;
volatile UINT32 HookCalls, HookArgument, HookTime;
volatile UINT32 Overruns, TaskOverruns;
volatile UINT32 KeptArrival;           /* the long instance's arrival, read as it ends */
volatile UINT32 Progress;              /* EDFTIME, as the long instance waits */
volatile UINT32 OtherRuns;

static UINT8 Hook(void *argument)
{
  HookCalls += 1;
  HookArgument = (UINT32)(UINTPTR)argument;
  HookTime = EDF_READ(EDFTIME);
  return CheckStop ? OS_OVERRUN_STOP : OS_OVERRUN_CONTINUE;
}

static void Task(void *argument)
{
  UINT32 k = Instances;
  UINT32 start = EDF_READ(EDFTIME);
  (void)argument;
  if (k < INSTANCES) {
     Starts[k] = start;
     Arrivals[k] = EDF_READ(EDFSTART);
  }
  Instances = k + 1;
  if (k == 1) {
     while (EDF_READ(EDFTIME) - start < 250)
        Progress = EDF_READ(EDFTIME);
     KeptArrival = EDF_READ(EDFSTART);
     TaskOverruns = OSGetTaskOverruns();
  }
  Overruns = OSGetOverruns();
  Ends += 1;
  OSEndTask();
}

static void Other(void *argument)
{
  (void)argument;
  OtherRuns += 1;
  OSEndTask();
}

int main(void)
{
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
  OSInitializeSystemClocks();
#endif
  OSCreateTask(Task, 0, 100, 100, (void *)0x5a);
  OSCreateTask(Other, 0, 1000, 1000, (void *)1);
  OSSetOverrunHook(Hook);
  return OSStartMultitasking(NULL, NULL);
}
