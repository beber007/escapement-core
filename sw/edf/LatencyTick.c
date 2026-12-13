/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The cycles from a task's arrival to its first instruction, timed from the very tick of
** the arrival by Xh3edf's own clock: the task reads the time and the phase within the
** tick (EDFTIME, EDFPHASE), and the arrival of its instance (EDFSTART). LatencyPico2
** times the same path from the idle loop's last stamp, which an early release (EDFLEAD)
** would interrupt before the arrival; this one holds with it. One task, of period
** 1000 ticks, over the idle loop of LatencyPico2; Results as there.
*/
#include "Escapement.h"
#include "edf.h"

#define SKIPPED 10

volatile struct {
  UINT32 Count, Sum, Min, Max, Last;
} Results = {0, 0, 0xFFFFFFFF, 0, 0};

static volatile UINT32 IdleStamp;

static void Stamp(void)
{
  while (TRUE)
     IdleStamp = __extension__ ({ UINT32 c;
                   __asm volatile ("csrr %0, mcycle" : "=r"(c) :: "memory"); c; });
}

static void LatencyTask(void *argument)
{
  UINT32 time, phase, again, latency;
  do {
     time = EDF_READ(EDFTIME);
     phase = EDF_READ(EDFPHASE);
     again = EDF_READ(EDFTIME);
  } while (again != time);
  latency = (time - EDF_READ(EDFSTART)) * EDF_TICK_CYCLES + phase;
  (void)argument;
  Results.Last = latency;
  Results.Count += 1;
  if (Results.Count > SKIPPED) {
     Results.Sum += latency;
     if (latency < Results.Min)
        Results.Min = latency;
     if (latency > Results.Max)
        Results.Max = latency;
  }
  OSEndTask();
}

int main(void)
{
  OSCreateTask(LatencyTask, 0, 1000, 1000, NULL);
  _OSIdleHook = Stamp;
  return OSStartMultitasking(NULL, NULL);
}
