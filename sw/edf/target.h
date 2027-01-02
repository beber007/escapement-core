/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** CheckEDF.c and CheckOverrun.c over Escapement's own kernel on Xh3edf rather than edf.c
** (make checks): what of edf.h they use, under the names they use it by. Included after
** Escapement's Escapement.h, whose port has _OSIdleHook too.
**
** An event-driven task has an event there, and ends by OSSuspendSynchronousTask, which
** queues it on that event: a write of EDFREL alone would leave the queue wrong, so
** OSReleaseTask signals the event. That kernel writes EDFREL itself, at once if the task
** waits for its event, else as the task ends.
*/
#ifndef TARGET_H
#define TARGET_H

#define EDF_TICK_CYCLES  XH3EDF_TICK_CYCLES
#define EDFTIME          XH3EDF_EDFTIME
#define EDFSEL           XH3EDF_EDFSEL
#define EDFABS           XH3EDF_EDFABS
#define EDFCFG           XH3EDF_EDFCFG
#define EDFPHASE         0xbce
#define EDFSTART         0xbcf
#define EDF_READ(csr)    _OSXh3edfRead(csr)
#define EDF_WRITE(csr,v) _OSXh3edfWrite(csr,(UINT32)(v))

#ifdef ESCAPEMENT_FIRM
extern const UINT32 CheckFirm[8][3];
#endif
static void *Events[XH3EDF_SLOTS] __attribute__((unused));

/* CreateEventTask: The event-driven task of a slot, the next one free. */
static inline BOOL CreateEventTask(void task(void *), INT32 workLoad, UINT32 slot)
{
  Events[slot] = OSCreateEventDescriptor();
#ifdef ESCAPEMENT_FIRM
  return OSCreateSynchronousTask(task,(INT32)CheckFirm[slot][2],workLoad,0,Events[slot],
                                 (void *)slot);
#else
  return OSCreateSynchronousTask(task,workLoad,Events[slot],(void *)slot);
#endif
}

#ifdef ESCAPEMENT_FIRM
#define OSCreateFirmTask(task,wcet,cycles,period,deadline,m,k,argument) \
           OSCreateTask(task,(INT32)(wcet),cycles,(INT32)(period),(INT32)(deadline), \
                        (UINT8)(m),(UINT8)(k),0,argument)
#define OSGetCycles()    EDF_READ(0xbd7)   /* EDFRUN */
#endif

#endif
