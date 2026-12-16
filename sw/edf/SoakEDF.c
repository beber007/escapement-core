/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The endurance of the board's SoC, as SoakPico2.c is a Pico 2's in Escapement, checked
** by tools/check_soak.py. Five periodic tasks, one of constrained deadline, and an
** event-driven one that the shortest releases, run for a random part of their execution
** each instance; with the buffer's check, a density of about 0.83. Each checks that it ends by its deadline,
** and the third that a buffer holds what it wrote. A heartbeat, once a second, checks
** that every task and the idle loop moved, and feeds the watchdog (fpga/soc_watchdog.v),
** which it arms at its first instance and checks armed after: a second is SOAK_SECOND
** ticks, 1 s whatever the SoC's tick (fpga/clock.mk), and the watchdog fires 3 s after
** its last feed.
**
** The watchdog resets the core, and the image starts again from its entry, its data as
** the run left them: main then reads why in WATCHDOG_REASON, sets SoakMarker to
** MARKER_RESET and stops, the core spinning, for the host to read. SCRATCH0 keeps the
** seconds of the run, which SoakSeconds keeps too.
**
** SoakEDFSim.elf and the others take a second of 4000 ticks, 32 ms at 8 us, as soc_sim runs
** only some 32,000 cycles a second of the host's time (fpga/README.md); the slowest
** task, of 2000 ticks, still runs twice in each.
**
** SOAK_HANG: at second 3 a task turns the interrupts off and spins, which only the
** watchdog sees. SOAK_FORCE: at second 3 the heartbeat resets the SoC through TRIGGER.
**
**   make -C sw/edf fpga
**   fpga/build-sim/soc_sim sw/edf/build-fpga/SoakEDFSim.elf --cycles 4000000 \
**     --symbol SoakMarker --symbol SoakSeconds --symbol SoakReason --symbol SoakScratch \
**     --symbol SoakLate --symbol SoakOverruns --symbol SoakStalled --symbol SoakMemory \
**     --symbol SoakUnarmed --symbol SoakSecond --dump SoakActivity 8 | tools/check_soak.py --seconds 7
*/
#include "Escapement.h"
#include "edf.h"
#include "watchdog.h"

#ifndef SOC_KHZ
#define SOC_KHZ     18750u         /* the SoC's clock, fpga/clock.mk */
#endif
#define US_PER_TICK (EDF_TICK_CYCLES * 1000u / SOC_KHZ)
#ifndef SOAK_SECOND
#define SOAK_SECOND (1000000u / US_PER_TICK)   /* ticks */
#endif
#define WATCHDOG_US (3u * SOAK_SECOND * US_PER_TICK)
#define TICK_CYCLES 12u            /* the RP2350's 12 MHz: the SoC's microsecond */
#define TRAP_AT     3u

#define MARKER       0x50414B53u   /* "SKAP": running */
#define MARKER_RESET 0x54535352u   /* "RSST": started again by the watchdog */

#define TASKS     6
#define IDLE      6
#define HEARTBEAT 7

/* Period, relative deadline and longest execution, in ticks; a period of 0 is the
** event-driven task, its deadline then its workload. */
static const UINT32 Tasks[TASKS][3] = {
  {100, 100, 15}, {250, 250, 30}, {400, 400, 40}, {1000, 600, 100},
  {2000, 2000, 200}, {0, 50, 8}
};

volatile UINT32 SoakMarker, SoakSeconds, SoakReason, SoakScratch;
volatile UINT32 SoakLate, SoakOverruns, SoakStalled, SoakMemory, SoakUnarmed;
volatile UINT32 SoakSecond = SOAK_SECOND;   /* for the checker */
volatile UINT32 SoakActivity[8];

static INT32 EventSlot = -1;
static UINT32 Random[TASKS];
#define WORDS 64
static volatile UINT32 Buffer[WORDS];
static volatile UINT32 Trap;
static UINT32 Seed = 1;            /* of the buffer's words */

static UINT32 Next(UINT32 *x)
{
  *x ^= *x << 13;
  *x ^= *x >> 17;
  *x ^= *x << 5;
  return *x;
}

/* Spin: About a tick's cycles for each tick of execution, preemptions aside. */
static void Spin(UINT32 ticks)
{
  for (volatile UINT32 i = 0; i < ticks * EDF_TICK_CYCLES / 7; i++)
     ;
}

/* Fill and Check: the buffer, from a seed; Check counts the words that differ. */
static void Fill(UINT32 seed)
{
  UINT32 i;
  for (i = 0; i < WORDS; i++)
     Buffer[i] = Next(&seed);
}

static UINT32 Check(UINT32 seed)
{
  UINT32 i, bad = 0;
  for (i = 0; i < WORDS; i++)
     bad += Buffer[i] != Next(&seed);
  return bad;
}

static UINT32 Deadline(UINT32 slot)
{
  UINT32 d;
  __asm volatile ("csrci mstatus, 8");
  EDF_WRITE(EDFSEL, slot);
  d = EDF_READ(EDFABS);
  __asm volatile ("csrsi mstatus, 8");
  return d;
}

static void Task(void *argument)
{
  UINT32 slot = (UINT32)(UINTPTR)argument;
  UINT32 deadline = Deadline(slot);
  UINT32 longest = Tasks[slot][2];
  Spin(longest / 2 + Next(&Random[slot]) % (longest / 2 + 1));
  if (slot == 0 && EventSlot >= 0)
     OSReleaseTask(EventSlot);
  if (slot == 2) {
     SoakMemory += Check(Seed);
     Seed = Next(&Seed) | 1;
     Fill(Seed);
  }
  #ifdef SOAK_HANG
     if (slot == 3 && Trap) {
        __asm volatile ("csrci mstatus, 8");
        while (TRUE)
           ;
     }
  #endif
  if ((INT32)(EDF_READ(EDFTIME) - deadline) > 0)
     SoakLate += 1;
  SoakActivity[slot] += 1;
  OSEndTask();
}

static void Heartbeat(void *argument)
{
  static UINT32 seen[8];
  UINT32 i;
  (void)argument;
  WATCHDOG_LOAD = WATCHDOG_US;     /* loaded before it is enabled: at 0, it fires at once */
  if (SoakSeconds == 0)
     WATCHDOG_CTRL |= WATCHDOG_ENABLE;
  else if (!(WATCHDOG_CTRL & WATCHDOG_ENABLE))
     SoakUnarmed += 1;
  if (SoakSeconds != 0)
     for (i = 0; i < 7; i++)
        if (SoakActivity[i] == seen[i])
           SoakStalled += 1;
  for (i = 0; i < 7; i++)
     seen[i] = SoakActivity[i];
  SoakSeconds += 1;
  WATCHDOG_SCRATCH[0] = SoakSeconds;
  SoakActivity[HEARTBEAT] += 1;
  if (SoakSeconds == TRAP_AT) {
     Trap = 1;
     #ifdef SOAK_FORCE
        WATCHDOG_CTRL |= WATCHDOG_TRIGGER;
     #endif
  }
  OSEndTask();
}

static UINT8 Overrun(void *argument)
{
  (void)argument;
  SoakOverruns += 1;
  return OS_OVERRUN_CONTINUE;
}

static void Idle(void)
{
  SoakActivity[IDLE] += 1;
}

int main(void)
{
  UINT32 slot;
  UINT32 reason = WATCHDOG_REASON;
  if (reason != 0) {
     SoakReason = reason;
     SoakScratch = WATCHDOG_SCRATCH[0];
     SoakMarker = MARKER_RESET;
     while (TRUE)
        ;
  }
  SoakMarker = MARKER;
  TICKS_WATCHDOG_CYCLES = TICK_CYCLES;
  TICKS_WATCHDOG_CTRL = 1;
  Fill(1);
  for (slot = 0; slot < TASKS; slot++) {
     Random[slot] = 0x9E3779B9u * (slot + 1);
     if (Tasks[slot][0] != 0)
        OSCreateTask(Task, 0, Tasks[slot][0], Tasks[slot][1], (void *)(UINTPTR)slot);
     else
        EventSlot = OSCreateEventTask(Task, Tasks[slot][1], (void *)(UINTPTR)slot);
  }
  OSCreateTask(Heartbeat, 0, SOAK_SECOND, SOAK_SECOND, NULL);
  OSSetOverrunHook(Overrun);
  _OSIdleHook = Idle;
  return OSStartMultitasking(NULL, NULL);
}
