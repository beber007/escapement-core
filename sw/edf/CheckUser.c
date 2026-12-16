/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** U-mode tasks (docs/umode.md, step 3; edf_a.S with EDF_UMODE). The code under the tasks
** enters U-mode at once; tasks 0, 1, 3 and 4 run in U-mode, task 2 in M-mode:
**
** - task 0, period 20 ticks, notes its sp: below the U-mode stack's top, and below task
**   1's when it preempts it, through task 2 or not (U over U);
** - task 1, period 200, spins 50 ticks;
** - task 2, M-mode, period 50, finds the external interrupts on (mie.MEIE);
** - task 3, period 100, faults at two instances in three, a store the PMP refuses
**   (cause 7) and a read of mstatus (cause 2): each ends at the fault, recorded;
** - task 4, period 300, a budget of 20 ticks, masks the interrupts and loops: each
**   instance ends at its budget, and the interrupts come back;
** - the code under the tasks reads EDFTIME in U-mode, masks the interrupts (task 0 does
**   not run) and unmasks them (it runs again), then takes the "end" call, which at
**   depth 0 is a fault: it goes to its stub, which starts it again;
** - the fault hook, in M-mode, is called at each fault.
**
** Results: the marker 0x55534552, the errors (a bit each, below), then task 0's runs,
** those over task 1, task 2's runs, task 3's starts and ends, task 4's starts, the
** faults, the restarts, the last fault's cause.
**   sim/rp2350/tb-edfw build/CheckUser.elf --cycles 1500000 --dump Results 11
*/
#include "Escapement.h"
#include "edf.h"

#define END_TICKS 4000
#define MARKER    0x55534552

/* Errors. */
#define E_SP0     (1u << 0)    /* task 0's sp out of place */
#define E_MEIE    (1u << 1)    /* task 2 found the interrupts off */
#define E_MASK    (1u << 2)    /* EDFUserMask's answers */
#define E_MASKED  (1u << 3)    /* task 0 ran while masked */
#define E_UNMASK  (1u << 4)    /* not after */
#define E_COUNTS  (1u << 5)    /* the faults, task 3's ends or task 4's starts */
#define E_RESTART (1u << 6)    /* the code under the tasks restarted not once */
#define E_OVER    (1u << 7)    /* task 0 never over task 1 */
#define E_END4    (1u << 8)    /* task 4 went on past its budget */
#define E_HOOK    (1u << 9)    /* the fault hook not called at each fault, or not in M */

volatile UINT32 Results[11];
static volatile UINT32 Errors, Runs0, Over1, Runs2, Starts3, Ends3, Faults3, Starts4,
                       Restarts, Busy1, Sp1, Past4, Hooked;
static UINT32 UStack[1024] __attribute__((aligned(16)));
static volatile UINT32 Locked[8] __attribute__((aligned(32)));

static inline UINT32 Sp(void)
{
  UINT32 v;
  __asm volatile ("mv %0, sp" : "=r"(v));
  return v;
}

static inline UINT32 Time(void)
{
  UINT32 v;
  __asm volatile ("csrr %0, 0xbc1" : "=r"(v));   /* EDFTIME, from U-mode */
  return v;
}

static void Spin(UINT32 ticks)
{
  UINT32 start = Time();
  while (Time() - start < ticks)
     ;
}

static void Task0(void *argument)
{
  UINT32 sp = Sp();
  (void)argument;
  if (sp > (UINT32)(UStack + 1024) || sp < (UINT32)UStack)
     Errors |= E_SP0;
  if (Busy1) {
     if (sp > Sp1)
        Errors |= E_SP0;
     Over1 += 1;
  }
  Runs0 += 1;
}

static void Task1(void *argument)
{
  (void)argument;
  Sp1 = Sp();
  Busy1 = 1;
  Spin(50);
  Busy1 = 0;
}

static void Task2(void *argument)
{
  UINT32 mie;
  (void)argument;
  __asm volatile ("csrr %0, mie" : "=r"(mie));
  if (!(mie & 1u << 11))
     Errors |= E_MEIE;
  Runs2 += 1;
}

static void Task3(void *argument)
{
  UINT32 k = Starts3++;
  (void)argument;
  if (k % 3 == 0) {
     Faults3 += 1;
     Locked[0] = 1;                                 /* the PMP refuses it */
  }
  else if (k % 3 == 1) {
     UINT32 v;
     Faults3 += 1;
     __asm volatile ("csrr %0, mstatus" : "=r"(v));  /* M-mode's */
     Locked[1] = v;
  }
  Ends3 += 1;
}

static void Task4(void *argument)
{
  (void)argument;
  Starts4 += 1;
  (void)EDFUserMask();
  for (;;)
     ;
  Past4 += 1;
}

void Under(void *argument);
/* The stub: the stack again, then the code under the tasks once more. */
__asm(".p2align 2\n"
      "Stub:\n"
      "  la   sp, UStack + 4096\n"
      "  li   a0, 1\n"
      "  j    Under\n");
extern void Stub(void);

void Under(void *argument)
{
  UINT32 m, n, runs;
  if (argument == 0) {
     /* The first time: the mask, then the end call, a fault at depth 0. */
     Spin(100);
     m = EDFUserMask();
     n = EDFUserMask();
     if (m == 0 || n != 0)
        Errors |= E_MASK;
     runs = Runs0;
     Spin(60);
     if (Runs0 != runs)
        Errors |= E_MASKED;
     EDFUserUnmask();
     Spin(60);
     if (Runs0 == runs)
        Errors |= E_UNMASK;
     (void)__extension__ ({ register UINT32 a0_ __asm__("a0") = 0;
        __asm volatile ("ecall" : "+r"(a0_) :: "memory"); a0_; });
     for (;;)
        ;
  }
  Restarts += 1;
  while (Time() < END_TICKS)
     ;
  if (Restarts != 1)
     Errors |= E_RESTART;
  if (Over1 == 0)
     Errors |= E_OVER;
  if (Past4 != 0)
     Errors |= E_END4;
  if (Hooked != EDFUserFault.Count)
     Errors |= E_HOOK;
  /* Task 3's faults and the end call at depth 0; task 3 ends at the instances
  ** that do not fault; task 4 starts every 300 ticks from 20. */
  if (EDFUserFault.Count != Faults3 + 1 || Ends3 != Starts3 - Faults3
      || Starts4 < (END_TICKS - 20) / 300 - 1)
     Errors |= E_COUNTS;
  Results[1] = Errors;
  Results[2] = Runs0;
  Results[3] = Over1;
  Results[4] = Runs2;
  Results[5] = Starts3;
  Results[6] = Ends3;
  Results[7] = Starts4;
  Results[8] = EDFUserFault.Count;
  Results[9] = Restarts;
  Results[10] = EDFUserFault.Cause;
  Results[0] = MARKER;
  for (;;)
     ;
}

/* Hook: In M-mode at each fault, which mstatus, M-mode's, shows. */
static void Hook(UINT32 done)
{
  UINT32 status;
  (void)done;
  __asm volatile ("csrr %0, mstatus" : "=r"(status));
  Hooked += 1;
}

/* Task 0 is held up by the masks: its overruns are counted, not fatal. */
static UINT8 Overrun(void *argument)
{
  (void)argument;
  return OS_OVERRUN_CONTINUE;
}

static void Idle(void)
{
  EDFEnterUser(Under, 0);
}

int main(void)
{
  /* Region 0: Locked, read only, R in bit 2 as the core reads it (the RP2350's erratum
  ** E6, docs/umode.md); region 1: the SRAM, 512 KB, all to U-mode. */
  __asm volatile ("csrw pmpaddr0, %0" :: "r"(((UINT32)Locked | (32 / 2 - 1)) >> 2));
  __asm volatile ("csrw pmpaddr1, %0" :: "r"((0x20000000u | (0x80000 / 2 - 1)) >> 2));
  __asm volatile ("csrs pmpcfg0, %0" :: "r"(0x1cu | 0x1fu << 8));
  OSCreateTask(EDF_USER_TASK(Task0), 0, 20, 20, 0);
  OSCreateTask(EDF_USER_TASK(Task1), 0, 200, 200, 0);
  OSCreateTask(Task2, 0, 50, 50, 0);
  OSCreateTask(EDF_USER_TASK(Task3), 0, 100, 100, 0);
  OSCreateTask(EDF_USER_TASK(Task4), 0, 300, 300, 0);
  OSSetBudget(4, 20);
  OSSetOverrunHook(Overrun);
  EDFSetUserStack(UStack + 1024);
  EDFUserStub = Stub;
  EDFUserFaultHook = Hook;
  _OSIdleHook = Idle;
  return OSStartMultitasking(NULL, NULL);
}
