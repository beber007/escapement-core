/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The kernel of escapement-core's scheduler, Xh3edf (docs/edf.md): the part of
** Escapement's API that its hard kernel's periodic tasks use (EscapementHard.h,
** v0.2.0-rc1), so that an example of Escapement builds against it unchanged. The core
** releases the tasks, orders them by deadline and preempts; this kernel only fills the
** slots, starts the time base, and runs each task in the handler of the interrupt the
** scheduler raises.
*/
#ifndef ESCAPEMENT_EDF_H
#define ESCAPEMENT_EDF_H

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

/* OSCreateEventTask: A task that runs when OSReleaseTask releases it, its deadline
** counted from then; it is Escapement's event-driven task without its event descriptor.
** Returns its slot, or -1 when the core has none left. */
INT32 OSCreateEventTask(void task(void *), INT32 deadline, void *argument);

/* OSReleaseTask: Releases the event-driven task of the slot, unless an instance of it is
** still active, which the release then leaves as it is. */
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
** few ticks on, then runs the idle loop, _OSIdleHook if set. */
BOOL OSStartMultitasking(void (*f)(void *), void *argument);

/* OSInitializeSystemClocks: Nothing here; the bench runs the core on clk_ref and the
** time base ticks every 150 cycles, a microsecond at 150 MHz. */
void OSInitializeSystemClocks(void);

/* OSGetOverruns: The slots whose task was still active at its next arrival, a bit each. */
UINT32 OSGetOverruns(void);

extern void (*_OSIdleHook)(void);

#endif
