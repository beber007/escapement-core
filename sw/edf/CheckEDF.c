/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** A set of tasks for Xh3edf whose schedule tools/check_edf.py checks against EDF: six
** periodic tasks of constrained deadlines, density 0.99, and an event-driven one that
** the shortest of them releases at each of its instances (OSReleaseTask). Each task
** logs its start, with the deadline the unit gave it, and its end, with mcycle and the
** scheduler's time, into Trace; the releases are logged too. CheckTasks gives the
** checker the timing, and Releases which task releases which.
**
**   sim/rp2350/tb-edf build/CheckEDF.elf --cycles 13000000 --dump CheckTasks 24 \
**     --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
**     --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
**
** make checks builds it over Escapement's own kernel too, for the SoC (target.h), which
** runs on fpga/build-sim/soc_sim with --no-stop and --symbol LateReleases besides.
**
** Built with CHECK_MK and EDF_MK, some instances are optional. It runs on
** tb-edfmk; --dump CheckFirm 24, --dump LeastCycles 8 and --symbol CheckShare give the
** checker what it needs of them.
**
** Built with CHECK_DM and EDF_DM, another set runs under deadline-monotonic priorities.
*/
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
#include "Escapement.h"   /* Escapement's kernel */
#include "target.h"
#else
#include "kernel.h"
#include "edf.h"
#endif

#define TRACE_EVENTS 4096
#define START 0u
#define END   1u
#define PEND  2u
#define DL    3u

/* Period, relative deadline and execution in ticks, of each slot; a period of 0 marks
** an event-driven task, its relative deadline then its workload. Releases gives, for
** each slot, the event-driven slot that each of its instances releases as it ends, or
** -1. The slots in use come first. */
#define RELEASE_TWICE (-1)
#if defined CHECK_TBS
/* CheckTBS: two event-driven tasks share the server. Each is released more often than
** its workload, so that a release finds the last deadline ahead and waits for it, or
** finds the task waiting or active and is kept, or lost behind one kept, and the
** server's deadline runs ahead of the time, which the other's release then counts
** from. */
const UINT32 CheckTasks[8][3] = {
  {100, 100, 10}, {250, 250, 20}, {1000, 600, 150}, {0, 150, 10},
  {0, 400, 100}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
const INT32 Releases[8] = {3, 4, -1, -1, -1, -1, -1, -1};
#elif defined CHECK_DM
/* CheckDM: the relative deadline is the priority. Slots 0 and 1 have the same one, for
** which the lower slot goes first: 0 arrives while 1 runs, and preempts it, and 1 while
** 0 runs, and waits. Slot 4 still runs late in its deadline, as others arrive whose
** absolute deadlines are after its own, which EDF would keep waiting. Slot 2 releases 5 twice as it
** ends, the second kept, and 0 releases 6: with no server, each one's deadline counts
** from its own release. Both are released before the start too, 6 first: 5, whose
** deadline is shorter, runs first. */
const UINT32 CheckTasks[8][3] = {
  {700, 600, 120}, {1500, 600, 150}, {400, 150, 30}, {2000, 1200, 200},
  {3000, 1900, 500}, {0, 300, 20}, {0, 700, 40}, {0, 0, 0}
};
const INT32 Releases[8] = {6, -1, 5, -1, -1, -1, -1, -1};
#undef RELEASE_TWICE
#define RELEASE_TWICE 2
#elif defined CHECK_LATER
/* CheckMKLater: under EDF_DM, an event-driven task of a later deadline than the optional
** instance, and a mandatory one of a later deadline still. An admission whose test leaves
** the first out makes the second miss its deadline. */
const UINT32 CheckTasks[8][3] = {
  {400, 400, 190}, {437, 157, 9}, {0, 431, 115}, {679, 464, 97},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
const INT32 Releases[8] = {-1, 2, -1, -1, -1, -1, -1, -1};
const UINT32 CheckFirm[8][3] = {
  {1, 2, 200}, {1, 1, 11}, {0, 0, 122}, {1, 1, 102},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
volatile UINT32 CheckShare;
volatile UINT32 LeastCycles[8] = { /* the fewest the unit counted in an instance */
  ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u
};
#elif defined CHECK_ORDER
/* CheckMKOrder: under EDF_DM, two optional instances that wait behind a mandatory one.
** Slot 2's comes a tick later each time: past the 30th, its absolute deadline is the later
** of the two, its relative one still the shorter, and its test must still come first. Slot 3's
** never have room. */
const UINT32 CheckTasks[8][3] = {
  {200, 60, 50}, {200, 180, 20}, {201, 150, 20}, {800, 190, 20},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
const INT32 Releases[8] = {-1, -1, -1, -1, -1, -1, -1, -1};
const UINT32 CheckFirm[8][3] = {
  {1, 1, 55}, {1, 2, 25}, {1, 2, 25}, {1, 2, 188},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
volatile UINT32 CheckShare;
volatile UINT32 LeastCycles[8] = { /* the fewest the unit counted in an instance */
  ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u
};
#elif defined CHECK_FULL
/* CheckMKFull: seven (1,2)-firm tasks whose optional instances arrive together, and a
** mandatory one that comes n ticks after their n-th arrival: some at the start of a test
** that has seven to choose from, which must not hold it up. A tick of 80 cycles brings
** an arrival there. The earliest deadline is not the first slot's. */
const UINT32 CheckTasks[8][3] = {
  {800, 750, 20}, {800, 740, 20}, {800, 730, 20}, {800, 720, 20},
  {800, 710, 20}, {800, 700, 20}, {800, 760, 20}, {801, 300, 20}
};
const INT32 Releases[8] = {-1, -1, -1, -1, -1, -1, -1, -1};
const UINT32 CheckFirm[8][3] = {
  {1, 2, 25}, {1, 2, 25}, {1, 2, 25}, {1, 2, 25},
  {1, 2, 25}, {1, 2, 25}, {1, 2, 700}, {1, 1, 25}
};
volatile UINT32 CheckShare;
volatile UINT32 LeastCycles[8] = { /* the fewest the unit counted in an instance */
  ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u
};
#elif defined CHECK_MK
/* CheckMK: (m,k)-firm tasks. Slot 1's n-th arrival falls n ticks after slot 0's, its
** deadline the later of the two: some may come in the middle of the test of slot 0's
** optional instance. Slot 1 releases slot 4. The whole load is past
** what the test admits: some instances are dropped. */
const UINT32 CheckTasks[8][3] = {
  {800, 300, 60}, {801, 400, 50}, {1300, 700, 150}, {2500, 2000, 300},
  {0, 300, 20}, {1603, 1400, 400}, {0, 0, 0}, {0, 0, 0}
};
#ifdef CHECK_QUIET
/* Slot 4 is never released, and the time starts at 2^31 (EDF_TIME0): its last deadline,
** 0, reads as one to come. The test must still keep room for it. */
const INT32 Releases[8] = {-1, -1, -1, -1, -1, -1, -1, -1};
#else
const INT32 Releases[8] = {-1, 4, -1, -1, -1, -1, -1, -1};
#endif
/* m, k and the execution declared, above the one of CheckTasks, which Spin approaches. */
const UINT32 CheckFirm[8][3] = {
  {1, 3, 71}, {1, 1, 60}, {2, 5, 170}, {1, 3, 335},
  {0, 0, 25}, {3, 4, 445}, {0, 0, 0}, {0, 0, 0}
};
volatile UINT32 CheckShare = 26;   /* above the event-driven task's 25 in 300, 22 in 1/256 */
volatile UINT32 LeastCycles[8] = { /* the fewest the unit counted in an instance */
  ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u, ~0u
};
#elif !defined CHECK_TIES
const UINT32 CheckTasks[8][3] = {
  {1000, 300, 60}, {1500, 1500, 250}, {700, 500, 60}, {2000, 1200, 200},
  {400, 150, 30}, {3000, 3000, 400}, {0, 200, 20}, {0, 0, 0}
};
const INT32 Releases[8] = {-1, -1, -1, -1, 6, -1, -1, -1};
/* Slot 4 releases slot 6 twice as it ends: the second release finds 6 active, is kept,
** and is all that releases 6's next instance, the server's last deadline 200 ticks on
** and slot 4's next release 400. CheckTBS cannot tell a kept release: its server runs
** ahead, and the next release always comes before the last deadline, to wait for it. */
#undef RELEASE_TWICE
#define RELEASE_TWICE 4
#else
/* CheckTies: task 1's second instance arrives with task 0's deadline while task 0 runs,
** and preempts it, the deadlines equal, as in Escapement; with EDF_TIES_STRICT it does
** not (docs/edf.md, "Differences from Escapement's kernel"). And so on at each of task 0's instances. */
const UINT32 CheckTasks[8][3] = {
  {1000, 1000, 700}, {500, 500, 100}, {0, 0, 0}, {0, 0, 0},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
const INT32 Releases[8] = {-1, -1, -1, -1, -1, -1, -1, -1};
#endif

/* What the checker must know of the kernel: EDF_LEAD, bit 8 unless EDF_TIES_STRICT, bit 9
** if the first instances arrive at tick 0, as over Escapement's kernel, rather than at
** EDF_START_LEAD, bit 10 with EDF_DM, bit 11 if a mandatory instance must come during a
** test, and from bit 16 the cycles of a tick. */
#ifndef EDF_LEAD
#define EDF_LEAD 0
#endif
#if defined ESCAPEMENT_VERSION_HARD_XH3EDF
volatile UINT32 CheckConfig;   /* main writes it, or the link drops it, unread */
#elif defined CHECK_FULL
volatile UINT32 CheckConfig = EDF_LEAD | 9u << 8 | (UINT32)EDF_TICK_CYCLES << 16;
#elif defined EDF_DM
volatile UINT32 CheckConfig = EDF_LEAD | 1u << 10 | (UINT32)EDF_TICK_CYCLES << 16;
#elif defined EDF_TIES_STRICT
volatile UINT32 CheckConfig = EDF_LEAD | (UINT32)EDF_TICK_CYCLES << 16;
#else
volatile UINT32 CheckConfig = EDF_LEAD | 1u << 8 | (UINT32)EDF_TICK_CYCLES << 16;
#endif

volatile UINT32 TraceCount;
volatile UINT32 Trace[2 * TRACE_EVENTS];
volatile UINT32 Overruns;       /* counted by the hook: a task may end no more after one */
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
volatile UINT32 LateReleases;   /* releases a tick's edge followed, their time in doubt */
#endif

/* IdleCheck: The idle loop. It sets the sixteen registers a call does not keep, and
** s0 and s4 to s11 that a call keeps, to values of its own, then checks them without
** end, counting its turns in RegisterChecks: a register that a handler or a task preempting it leaves changed is
** written to RegisterFault, by its number in this list, from 1, and the loop stops. */
volatile UINT32 RegisterChecks;
volatile UINT32 RegisterFault;
void IdleCheck(void);
__asm__(
"    .text\n"
"    .global IdleCheck\n"
"IdleCheck:\n"
"    la   s2, RegisterChecks\n"
"    li   ra, 0x5a010101\n"
"    li   t0, 0x5a020202\n"
"    li   t1, 0x5a030303\n"
"    li   t2, 0x5a040404\n"
"    li   a0, 0x5a050505\n"
"    li   a1, 0x5a060606\n"
"    li   a2, 0x5a070707\n"
"    li   a3, 0x5a080808\n"
"    li   a4, 0x5a090909\n"
"    li   a5, 0x5a0a0a0a\n"
"    li   a6, 0x5a0b0b0b\n"
"    li   a7, 0x5a0c0c0c\n"
"    li   t3, 0x5a0d0d0d\n"
"    li   t4, 0x5a0e0e0e\n"
"    li   t5, 0x5a0f0f0f\n"
"    li   t6, 0x5a101010\n"
"    li   s0, 0x5a111111\n"
"    li   s4, 0x5a121212\n"
"    li   s5, 0x5a131313\n"
"    li   s6, 0x5a141414\n"
"    li   s7, 0x5a151515\n"
"    li   s8, 0x5a161616\n"
"    li   s9, 0x5a171717\n"
"    li   s10, 0x5a181818\n"
"    li   s11, 0x5a191919\n"
"1:\n"
"    li   s1, 0x5a010101\n"
"    li   s3, 1\n"
"    bne  ra, s1, 2f\n"
"    li   s1, 0x5a020202\n"
"    li   s3, 2\n"
"    bne  t0, s1, 2f\n"
"    li   s1, 0x5a030303\n"
"    li   s3, 3\n"
"    bne  t1, s1, 2f\n"
"    li   s1, 0x5a040404\n"
"    li   s3, 4\n"
"    bne  t2, s1, 2f\n"
"    li   s1, 0x5a050505\n"
"    li   s3, 5\n"
"    bne  a0, s1, 2f\n"
"    li   s1, 0x5a060606\n"
"    li   s3, 6\n"
"    bne  a1, s1, 2f\n"
"    li   s1, 0x5a070707\n"
"    li   s3, 7\n"
"    bne  a2, s1, 2f\n"
"    li   s1, 0x5a080808\n"
"    li   s3, 8\n"
"    bne  a3, s1, 2f\n"
"    li   s1, 0x5a090909\n"
"    li   s3, 9\n"
"    bne  a4, s1, 2f\n"
"    li   s1, 0x5a0a0a0a\n"
"    li   s3, 10\n"
"    bne  a5, s1, 2f\n"
"    li   s1, 0x5a0b0b0b\n"
"    li   s3, 11\n"
"    bne  a6, s1, 2f\n"
"    li   s1, 0x5a0c0c0c\n"
"    li   s3, 12\n"
"    bne  a7, s1, 2f\n"
"    li   s1, 0x5a0d0d0d\n"
"    li   s3, 13\n"
"    bne  t3, s1, 2f\n"
"    li   s1, 0x5a0e0e0e\n"
"    li   s3, 14\n"
"    bne  t4, s1, 2f\n"
"    li   s1, 0x5a0f0f0f\n"
"    li   s3, 15\n"
"    bne  t5, s1, 2f\n"
"    li   s1, 0x5a101010\n"
"    li   s3, 16\n"
"    bne  t6, s1, 2f\n"
"    li   s1, 0x5a111111\n"
"    li   s3, 17\n"
"    bne  s0, s1, 2f\n"
"    li   s1, 0x5a121212\n"
"    li   s3, 18\n"
"    bne  s4, s1, 2f\n"
"    li   s1, 0x5a131313\n"
"    li   s3, 19\n"
"    bne  s5, s1, 2f\n"
"    li   s1, 0x5a141414\n"
"    li   s3, 20\n"
"    bne  s6, s1, 2f\n"
"    li   s1, 0x5a151515\n"
"    li   s3, 21\n"
"    bne  s7, s1, 2f\n"
"    li   s1, 0x5a161616\n"
"    li   s3, 22\n"
"    bne  s8, s1, 2f\n"
"    li   s1, 0x5a171717\n"
"    li   s3, 23\n"
"    bne  s9, s1, 2f\n"
"    li   s1, 0x5a181818\n"
"    li   s3, 24\n"
"    bne  s10, s1, 2f\n"
"    li   s1, 0x5a191919\n"
"    li   s3, 25\n"
"    bne  s11, s1, 2f\n"
"    lw   s1, 0(s2)\n"
"    addi s1, s1, 1\n"
"    sw   s1, 0(s2)\n"
"    j    1b\n"
"2:  la   s1, RegisterFault\n"
"    sw   s3, 0(s1)\n"
"3:  j    3b\n"
);

static void Record(UINT32 cycle, UINT32 type, UINT32 slot, UINT32 flag, UINT32 time)
{
  UINT32 n = TraceCount;
  if (n < TRACE_EVENTS) {
     Trace[2 * n] = cycle;
     Trace[2 * n + 1] = type << 30 | slot << 26 | flag << 25 | (time & 0x1ffffff);
     TraceCount = n + 1;
  }
}

/* Log: An event, interrupts off. A START is followed by a DL, the deadline the unit gave
** the instance. A PEND releases its slot: csrrw gives the time of the release exactly,
** and the flag tells that the slot was active, which keeps the release for the end of
** its instance. A PEND and an END wait for the middle of a tick, so that no tick's edge,
** at which the unit makes the releases that wait, falls between the read of EDFCFG and
** the release, nor between an END and the EDFDONE that follows it: an END leaves the
** interrupts off for the kernel's handler. A START does not wait, its time measured.
** Over Escapement's kernel, a release and an event-driven task's end go through the
** event's queue: they wait for the tick's start. A release takes 180 to 211 cycles
** (2026-12-22, soc_sim), more than a tick, and the write that makes it comes last: its
** time is read after it. The phase read then tells that no edge fell in between. One that
** finds the slot active, or waiting for its last deadline, writes nothing, and is kept or
** lost at the time it was asked for. */
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
#define PHASE_END 25
#define PHASE_RELEASED 40   /* more than from the write of EDFREL to the phase's read */
#else
#define PHASE_END (EDF_TICK_CYCLES - 60)
#endif
static void Log(UINT32 type, UINT32 slot)
{
  UINT32 cycle, time, phase, config, flag = 0;
  for (;;) {
     __asm volatile ("csrci mstatus, 8");
     if (type == START)
        break;
     phase = EDF_READ(EDFPHASE);
     if (phase >= 10 && phase < PHASE_END)
        break;
     __asm volatile ("csrsi mstatus, 8");
  }
  __asm volatile ("csrr %0, mcycle" : "=r"(cycle));
  time = EDF_READ(EDFTIME);
  if (type == PEND) {
     EDF_WRITE(EDFSEL, slot);
     config = EDF_READ(EDFCFG);
     flag = config >> 2 & 1;
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
     OSScheduleSuspendedTask(Events[slot]);
     if ((config & 12) == 0) {   /* neither active nor waiting: released */
        phase = EDF_READ(EDFPHASE);
        __asm volatile ("csrr %0, mcycle" : "=r"(cycle));
        time = EDF_READ(EDFTIME);
        if (phase < PHASE_RELEASED || phase > EDF_TICK_CYCLES - 10)
           LateReleases += 1;
     }
#else
     __asm volatile ("csrrw %0, 0xbcb, %1" : "=r"(time) : "r"(slot));
#endif
  }
  Record(cycle, type, slot, flag, time);
  if (type == START) {
     EDF_WRITE(EDFSEL, slot);
     Record(cycle, DL, slot, 0, EDF_READ(EDFABS));
  }
  if (type != END)
     __asm volatile ("csrsi mstatus, 8");
}

/* Spin: About a tick's cycles for each tick of the task's execution, preemptions
** aside. */
static void Spin(UINT32 ticks)
{
  for (volatile UINT32 i = 0; i < ticks * EDF_TICK_CYCLES / 7; i++)
     ;
}

/* CountOverrun: Without a hook, or if it returned another value, the kernel would stop at
** the first overrun, and the trace with it (#11). */
static UINT8 CountOverrun(void *argument)
{
  (void)argument;
  Overruns += 1;
  return OS_OVERRUN_CONTINUE;
}

static void Task(void *argument)
{
  UINT32 slot = (UINT32)argument;
  Log(START, slot);
  Spin(CheckTasks[slot][2]);
  if (Releases[slot] >= 0)
     Log(PEND, Releases[slot]);
  if ((INT32)slot == RELEASE_TWICE)
     Log(PEND, Releases[slot]);
#ifdef CHECK_MK
  if (OSGetCycles() < LeastCycles[slot])
     LeastCycles[slot] = OSGetCycles();
#endif
  Log(END, slot);
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
  if (CheckTasks[slot][0] == 0)
     OSSuspendSynchronousTask();
#endif
  OSEndTask();
}

#ifdef CHECK_DM
/* ReleaseBeforeStart: A release at time 0, the time base not started. It is logged at the
** last cycle there is, mcycle not counting yet, so that the checker does not place the
** first tick by it. */
static void ReleaseBeforeStart(UINT32 slot)
{
  Record(0xFFFFFFFFu, PEND, slot, 0, 0);
  OSReleaseTask(slot);
}
#endif

int main(void)
{
  UINT32 slot;
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
  OSInitializeSystemClocks();
#if defined CHECK_MK && !defined CHECK_FULL
  CheckShare = 22;   /* the share that kernel keeps: 25 / 300 in 1/256, up */
#endif
#if SCHEDULER_REAL_TIME_MODE == DEADLINE_MONOTONIC_SCHEDULING
  CheckConfig = 6u << 8 | (UINT32)EDF_TICK_CYCLES << 16;
#elif defined CHECK_FULL
  CheckConfig = 11u << 8 | (UINT32)EDF_TICK_CYCLES << 16;
#else
  CheckConfig = 3u << 8 | (UINT32)EDF_TICK_CYCLES << 16;
#endif
#endif
  for (slot = 0; slot < 8 && CheckTasks[slot][1] != 0; slot++)
     if (CheckTasks[slot][0] != 0)
#ifdef CHECK_MK
        OSCreateFirmTask(Task, CheckFirm[slot][2], 0, CheckTasks[slot][0],
                         CheckTasks[slot][1], CheckFirm[slot][0], CheckFirm[slot][1],
                         (void *)slot);
#else
        OSCreateTask(Task, 0, CheckTasks[slot][0], CheckTasks[slot][1], (void *)slot);
#endif
     else
#ifdef ESCAPEMENT_VERSION_HARD_XH3EDF
        CreateEventTask(Task, CheckTasks[slot][1], slot);
#else
        OSCreateEventTask(Task, CheckTasks[slot][1], (void *)slot);
#endif
#ifdef CHECK_DM
  ReleaseBeforeStart(6);
  ReleaseBeforeStart(5);
#endif
#if defined CHECK_MK && !defined ESCAPEMENT_VERSION_HARD_XH3EDF
  for (slot = 0; slot < 8 && CheckTasks[slot][1] != 0; slot++)
     OSSetExecution(slot, CheckFirm[slot][2]);
  OSSetAperiodicUtilization(CheckShare);
#endif
  OSSetOverrunHook(CountOverrun);
  _OSIdleHook = IdleCheck;
  return OSStartMultitasking(NULL, NULL);
}
