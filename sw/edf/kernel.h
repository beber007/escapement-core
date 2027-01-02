/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The test kernel of escapement-core's scheduler, Xh3edf (docs/edf.md). It checks the
** unit and measures it; the kernel to write an application on is Escapement's own, whose
** target for this core, still experimental, has its hard kernel's API, or its soft
** kernel's with FIRM=1 (README.md, "Escapement's own port"). The core
** releases the tasks, orders them by deadline and preempts; this kernel only fills the
** slots, starts the time base, and runs each task in the handler of the interrupt the
** scheduler raises.
**
** Its calls for periodic tasks are named as those of Escapement's hard kernel and take
** the same arguments, so that LatencyPico2.c, which measures both, builds here unchanged:
** the Makefile gives it an Escapement.h that includes this file.
*/
#ifndef KERNEL_H
#define KERNEL_H

#include <stdint.h>
#include <stddef.h>

typedef uint8_t  UINT8;
typedef int8_t   INT8;
typedef uint16_t UINT16;
typedef int16_t  INT16;
typedef uint32_t UINT32;
typedef int32_t  INT32;
typedef uintptr_t UINTPTR;
typedef UINT8    BOOL;
#ifndef TRUE
   #define TRUE  1
   #define FALSE 0
#endif

#define ESCAPEMENT_VERSION_HARD
#define ESCAPEMENT_VERSION_EDF   /* the scheduler is the core's */

/* OSCreateTask: A periodic task, as Escapement's hard kernel takes it; the period is
** periodCycles * 2^30 + periodOffset ticks, and must stay below 2^31 here. Returns FALSE
** when the core has no slot left or the period is too long. */
BOOL OSCreateTask(void task(void *), UINT16 periodCycles, INT32 periodOffset,
                  INT32 deadline, void *argument);

#ifdef EDF_MK
/* OSCreateFirmTask: An (m,k)-firm periodic task, as Escapement's soft kernel takes it
** (docs/mk-firm.md): of any k consecutive instances m are mandatory, the first among
** them. The others run only if they can end by their deadline, tested when no other task
** is ready, or are dropped. wcet is the task's longest execution, in ticks, with the
** kernel's way in and out of an instance that preempts another, which OSGetMaxCycles leaves
** out: some 61 cycles, 22 with register windows (2027-01-01, tb-edfmk). With m equal
** to k every instance is mandatory; a task of OSCreateTask is so too, but the test
** does not know its execution: give it by OSSetExecution. For a core with EDF_MK: on
** another the write of EDFMK traps, before the start to address 0, and the image does
** not go on. OSCreateTask writes it too in such an image. */
BOOL OSCreateFirmTask(void task(void *), INT32 wcet, UINT16 periodCycles,
                      INT32 periodOffset, INT32 deadline, UINT8 m, UINT8 k,
                      void *argument);

/* OSSetExecution: The longest execution of the slot's task, in ticks, for that test, with
** the kernel's way in and out as for OSCreateFirmTask. Event-driven tasks count by it
** under EDF_DM alone: one without it is left out of the test, and an admission can then
** make it or a mandatory task miss its deadline. FALSE for a slot not created. */
BOOL OSSetExecution(INT32 slot, INT32 wcet);

/* OSSetAperiodicUtilization: Under EDF, the share of the processor, in 1/256, that the
** test leaves to the event-driven tasks: the sum of each one's execution, the kernel's way
** in and out with it as above, over its workLoad. 0 until called: nothing is then kept for
** them, and they can make an admitted instance miss its deadline. */
void OSSetAperiodicUtilization(UINT8 share);
#endif

/* OSCreateEventTask: A task that runs when OSReleaseTask releases it; it is Escapement's
** event-driven task without its event descriptor. As in Escapement, a total bandwidth
** server gives its deadlines: the later of the release and the last deadline the
** server gave, plus workLoad, the task's execution time over the share of the processor
** left to event-driven tasks. Built with EDF_DM there is no server: the deadline is the
** release plus workLoad. Returns its slot, or -1 when the core has none left. */
INT32 OSCreateEventTask(void task(void *), INT32 workLoad, void *argument);

/* OSReleaseTask: Releases the event-driven task of the slot. A release before the
** deadline of its last instance waits for that deadline. One that finds an instance
** still active, or a release waiting, is kept and releases the task when that instance
** ends, as Escapement keeps a signal; a second one is lost. */
static inline void OSReleaseTask(INT32 slot)
{
  __asm volatile ("csrw 0xbcb, %0" :: "r"(slot));
}

/* OSEndTask: Ends the task's instance. Escapement's API makes it the very last
** instruction of a task (EscapementHard.h); here it is the task's return, so that the
** registers a call keeps, s0 to s11, come back to the task it preempted by the task's
** own epilogue, and the handler need not save them. Called from a function the task
** calls, it would return from that function only: it must be the task's last
** statement, as the API says. */
#define OSEndTask() return

/* OSStartMultitasking: Starts the time base, the first instances arriving together a
** few ticks on, then runs the idle loop, _OSIdleHook if set. Built with EDF_DM, the tasks
** run under deadline-monotonic priorities, the first created first among equals, and it
** returns FALSE on a core without them. */
BOOL OSStartMultitasking(void (*f)(void *), void *argument);

/* OSInitializeSystemClocks: Nothing here; the bench runs the core on clk_ref and the
** time base ticks every EDF_TICK_CYCLES (edf.h): 150 cycles, a microsecond at 150 MHz,
** and on the board's SoC too, 8 us at 18.75 MHz. */
void OSInitializeSystemClocks(void);

/* Overruns, as in Escapement's hard kernel (EscapementHard.h, "OVERRUNS"): a periodic
** task still active at its next arrival overruns. The core skips that release, the task
** next released one period later, and the instance under way keeps its deadline. The
** kernel counts it and calls the hook, in the core's timer interrupt, above every task;
** without a hook, or unless it returns OS_OVERRUN_CONTINUE, the system stops:
** interrupts off, a loop for ever. Two overruns of a task before the hook runs, a few
** cycles after the first, count as one. */
#define OS_OVERRUN_STOP      0
#define OS_OVERRUN_CONTINUE  1

/* OSSetOverrunHook: The function the kernel calls at each overrun, NULL for none. It
** receives the argument the task was created with, and must be short. */
void OSSetOverrunHook(UINT8 (*hook)(void *argument));

/* OSSetDeviceHandler: With EDF_DEVICES, the function the kernel calls on the interrupt
** of a device's line, below the scheduler's (the RP2350's: IO_IRQ_BANK0 is 21), and the
** line enabled at the highest priority, 15: it preempts any task but one of line 15, or 14 with EDF_MK.
** The handler runs in M-mode with interrupts off: it must be short, clear its device's
** interrupt, and leave the work to an event-driven task it releases (OSReleaseTask).
** Returns FALSE for a line of the scheduler's or without EDF_DEVICES. Call it before
** OSStartMultitasking. Not in Escapement's API. */
BOOL OSSetDeviceHandler(UINT32 line, void handler(void));

/* OSGetOverruns: The overruns of all tasks since the start. */
UINT32 OSGetOverruns(void);

/* OSGetTaskOverruns: The overruns of the periodic task that calls it, 0 when called by
** an event-driven task, which cannot overrun, or outside a task. */
UINT32 OSGetTaskOverruns(void);

/* Budgets, which Escapement's EscapementHard.c does not have: the core counts the cycles
** each instance of a task runs, its handlers above it left out (docs/edf.md,
** "Budgets"). An instance that runs past its budget raises the timer interrupt as an
** overrun does, once, and the kernel counts it and calls the budget hook; without a
** hook, or if it returns OS_OVERRUN_CONTINUE, the task goes on, else the system stops
** as at an overrun. The budget is in ticks, as Escapement's wcet; the counts are in
** cycles. A core built without budgets (EDF_BUDGET_BITS 0) traps at these calls. */

/* OSSetBudget: The budget of the task of the slot, periodic or event-driven, from its
** next instance; 0 for none. Slots are numbered from 0 in the order of creation,
** periodic and event-driven alike; OSCreateEventTask returns its slot. Returns FALSE,
** and leaves the task without a budget, for a budget longer than the core counts, 2^24
** cycles by default; FALSE for a slot not created. */
BOOL OSSetBudget(INT32 slot, UINT32 ticks);

/* OSSetBudgetHook: The function the kernel calls when an instance runs past its
** budget, NULL for none. It receives the task's argument, and must be short. */
void OSSetBudgetHook(UINT8 (*hook)(void *argument));

/* OSGetBudgetOverruns: The instances of all tasks that ran past their budget. */
UINT32 OSGetBudgetOverruns(void);

/* OSGetMaxCycles: The most cycles an instance of the slot's task ran, among those
** that ended; with a budget or without. */
UINT32 OSGetMaxCycles(INT32 slot);

/* OSGetTaskCycles: The cycles of the slot's instance under way, or of its last. In the
** budget hook, those of the instance that ran past its budget: a task that preempts
** it may have been claimed before the hook runs. */
UINT32 OSGetTaskCycles(INT32 slot);

/* OSGetCycles: The cycles the calling task's instance has run so far. */
static inline UINT32 OSGetCycles(void)
{
  UINT32 v;
  __asm volatile ("csrr %0, 0xbd7" : "=r"(v));
  return v;
}

extern void (*_OSIdleHook)(void);

#endif
