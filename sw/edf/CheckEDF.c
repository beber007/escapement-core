/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** A set of tasks for Xh3edf whose schedule tools/check_edf.py checks against EDF: six
** periodic tasks of constrained deadlines, density 0.99, and an event-driven one that
** the shortest of them releases at each of its instances (OSReleaseTask). Each task
** logs its start and its end, with mcycle and the scheduler's time, into Trace; the
** event-driven one's release is logged too. CheckTasks gives the checker the timing.
**
**   sim/rp2350/tb-edf build/CheckEDF.elf --cycles 13000000 --dump CheckTasks 24 \
**     --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
**     --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
*/
#include "Escapement.h"
#include "edf.h"

#define TRACE_EVENTS 4096
#define START 0u
#define END   1u
#define PEND  2u
#define EVENT_SLOT 6

/* Period, relative deadline and execution in ticks, of each slot; a period of 0 marks
** the event-driven task. */
#ifndef CHECK_TIES
const UINT32 CheckTasks[8][3] = {
  {1000, 300, 60}, {1500, 1500, 250}, {700, 500, 60}, {2000, 1200, 200},
  {400, 150, 30}, {3000, 3000, 400}, {0, 200, 20}, {0, 0, 0}
};
#else
/* CheckTies: task 1's second instance arrives with task 0's deadline while task 0 runs,
** and does not preempt it, the deadlines equal; with EDF_TIES_PREEMPT it does, as in
** Escapement 0.2 (docs/edf.md, "Differences from Escapement's kernel"). And so on at each of task 0's instances. */
const UINT32 CheckTasks[8][3] = {
  {1000, 1000, 700}, {500, 500, 100}, {0, 0, 0}, {0, 0, 0},
  {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}
};
#endif

/* What the checker must know of the kernel: EDF_LEAD, and bit 8 for EDF_TIES_PREEMPT. */
#ifndef EDF_LEAD
#define EDF_LEAD 0
#endif
#ifdef EDF_TIES_PREEMPT
volatile UINT32 CheckConfig = EDF_LEAD | 1u << 8;
#else
volatile UINT32 CheckConfig = EDF_LEAD;
#endif

volatile UINT32 TraceCount;
volatile UINT32 Trace[2 * TRACE_EVENTS];
volatile UINT32 Overruns;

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

/* Log: An event, interrupts off; a PEND releases its slot in the same breath, so that
** the time logged is the one its deadline counts from. */
static void Log(UINT32 type, UINT32 slot)
{
  UINT32 n, cycle, time;
  __asm volatile ("csrci mstatus, 8");
  __asm volatile ("csrr %0, mcycle" : "=r"(cycle));
  time = EDF_READ(EDFTIME);
  if (type == PEND) {
     /* The time the release counted its deadline from, exactly: a tick may fall
     ** between the read above and the release. A release of a slot still active is
     ** lost, and its deadline that of the instance before: the time read stays. */
     EDF_WRITE(EDFSEL, slot);
     if (!(EDF_READ(EDFCFG) & 4)) {
        OSReleaseTask(slot);
        time = EDF_READ(EDFABS) - CheckTasks[slot][1];
     }
  }
  n = TraceCount;
  if (n < TRACE_EVENTS) {
     Trace[2 * n] = cycle;
     Trace[2 * n + 1] = type << 30 | slot << 26 | (time & 0x3ffffff);
     TraceCount = n + 1;
  }
  __asm volatile ("csrsi mstatus, 8");
}

/* Spin: Some 150 cycles a tick of the task's execution, preemptions aside. */
static void Spin(UINT32 ticks)
{
  for (volatile UINT32 i = 0; i < ticks * 150 / 7; i++)
     ;
}

static void Task(void *argument)
{
  UINT32 slot = (UINT32)argument;
  Log(START, slot);
  Spin(CheckTasks[slot][2]);
  if (slot == 4) {
     Log(PEND, EVENT_SLOT);
  }
  Overruns |= OSGetOverruns();
  Log(END, slot);
  OSEndTask();
}

int main(void)
{
  UINT32 slot;
  for (slot = 0; slot < 6 && CheckTasks[slot][0] != 0; slot++)
     OSCreateTask(Task, 0, CheckTasks[slot][0], CheckTasks[slot][1], (void *)slot);
  if (CheckTasks[EVENT_SLOT][1] != 0)
     OSCreateEventTask(Task, CheckTasks[EVENT_SLOT][1], (void *)EVENT_SLOT);
  _OSIdleHook = IdleCheck;
  return OSStartMultitasking(NULL, NULL);
}
