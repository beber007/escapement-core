/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The margin of the (m,k)-firm admission test (edf.c, ADMIT_MARGIN; docs/mk-firm.md),
** checked by tools/check_margin.py: built for a tick of 10 cycles, of which the way from
** the test to the task's first instruction takes several, where it takes one of 150.
**
** One (1,2)-firm task of period 300 ticks and deadline 200. Before each optional
** instance it declares a tick more, from 80 to 199, and each instance runs to just under
** what it declared. Another task preempts it every 50 ticks and declares its execution
** with the kernel's way in and out, as kernel.h asks. Every one admitted must end before
** its deadline; the longest must be dropped, and the shortest admitted.
**
**   sim/rp2350/tb-edfmk build/CheckMargin.elf --cycles 900000 --symbol Optional \
**     --symbol Admitted --symbol Late --symbol Longest | tools/check_margin.py
*/
#include "kernel.h"
#include "edf.h"

#define PERIOD   300
#define DEADLINE 200
#define FIRST    80

volatile UINT32 Optional;   /* optional instances that came */
volatile UINT32 Admitted;   /* those that ran */
volatile UINT32 Late;       /* those that ended at their deadline or after */
volatile UINT32 Longest;    /* the longest execution declared of those, in ticks */
static UINT32 Declared = FIRST;

/* 12 ticks declared: some 60 cycles of its own, and some 60 of the kernel. */
static void Preempting(void *argument)
{
  while (EDF_READ(EDFRUN) < 50);
  OSEndTask();
}

static void Firm(void *argument)
{
  UINT32 arrival = EDF_READ(EDFSTART);
  /* The pattern (1,2) makes every other arrival mandatory, the first among them. */
  BOOL optional = (arrival - EDF_START_LEAD) / PERIOD & 1;
  /* 40 cycles are left for what follows the loop, up to the read of the time. */
  while (EDF_READ(EDFRUN) < Declared * EDF_TICK_CYCLES - 40);
  if (optional) {
     if ((INT32)(EDF_READ(EDFTIME) - (arrival + DEADLINE)) >= 0)
        Late += 1;
     Admitted += 1;
     Longest = Declared;
  }
  else {
     Declared = FIRST + Optional;
     if (Declared < DEADLINE) {
        OSSetExecution(0,Declared);
        Optional += 1;
     }
     else   /* the sweep is over: nothing more is admitted */
        OSSetExecution(0,DEADLINE);
  }
  OSEndTask();
}

int main(void)
{
  OSInitializeSystemClocks();
  OSCreateFirmTask(Firm,FIRST,0,PERIOD,DEADLINE,1,2,NULL);
  OSCreateFirmTask(Preempting,12,0,50,20,1,1,NULL);
  return OSStartMultitasking(NULL,NULL);
}
