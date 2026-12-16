/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Escapement Forth (github.com/beber007/escapement-forth) on the board's SoC (fpga/):
** its sources as they are, over the kernel of Xh3edf (sw/edf) and the SoC's UART.
**
** One core: the console is the idle loop, as in the Forth's web page (web/platform_web.c),
** and the slots' tasks, one a period as in its pico/main.c, preempt it. A word that runs
** past its budget is cut at NEXT, as on the Pico; one that never reaches NEXT, a word of
** C stuck, holds the core: there is no second core here to restart the first.
**
** Time: the SoC's clock is SOC_KHZ, 12.5 MHz unless fpga/clock.mk says otherwise, and
** the kernel's tick EDF_TICK_CYCLES, a whole number of microseconds, 10 by default;
** ForthNow counts microseconds from the tick and its phase.
**
** With EDF_UMODE (make umode, docs/umode.md), the console and the slots' tasks run in
** U-mode, the PMP keeping them to the high half of the SRAM for writes (forth_u.ld). A
** word that faults stops there: in a slot, the kernel ends the task and the word is
** stopped, its error FORTH_STALLED; at the console, the interpreter starts again, its
** stacks emptied, after a line that says the fault. A slot's task has a kernel budget
** too, half its period, which stops a word of C stuck there the same way.
*/
#include "Escapement.h"
#include "edf.h"
#include "uart.h"
#include "forth.h"
#include "forth_platform.h"
#include "slots.h"

#ifndef SOC_KHZ
#define SOC_KHZ       12500        /* the SoC's clock, fpga/clock.mk */
#endif
#define TICK_US       (EDF_TICK_CYCLES * 1000 / SOC_KHZ)
#define BREAK_CHAR    0x03         /* Ctrl-C */
#define INPUT         256u         /* bytes received, not yet read by the console */
#define RING          256u         /* what the slots print, as the Pico keeps it */

#if EDF_TICK_CYCLES * 1000 % SOC_KHZ != 0
   #error "the tick is not a whole number of microseconds"
#endif

volatile uint32_t Overruns;
static char Line[FORTH_LINE];
static uint8_t Input[INPUT];
static uint32_t InputHead, InputTail, Breaks;
static char Ring[RING];
static volatile uint32_t RingHead, RingTail, Dropped;
static volatile int InSlot;

/* The C library the compiler may call. */
void *memset(void *s, int c, size_t n)
{
  unsigned char *p = s;
  while (n--)
     *p++ = (unsigned char)c;
  return s;
}

void *memcpy(void *d, const void *s, size_t n)
{
  unsigned char *p = d;
  const unsigned char *q = s;
  while (n--)
     *p++ = *q++;
  return d;
}

/* Pump: What the UART received, into Input, a Ctrl-C counted; called by the console
** alone, so that a slot never takes a byte from under it. */
static void Pump(void)
{
  INT32 c;
  while ((c = UartGet()) >= 0)
     if (InputHead - InputTail < INPUT) {   /* else lost, a Ctrl-C too, uncounted */
        if (c == BREAK_CHAR)
           Breaks += 1;
        Input[InputHead++ % INPUT] = (uint8_t)c;
     }
}

static void Send(char c)
{
  if (c == '\n')
     UartPut('\r');
  UartPut(c);
}

/* Drain: What the slots printed, out between the console's lines and while it waits. */
static void Drain(void)
{
  while (RingTail != RingHead)
     Send(Ring[RingTail++ % RING]);
}

/* ForthEmit: The console's bytes go out at once; a slot's wait in the ring, those past
** RING dropped and counted, as on the Pico: a slot must not wait for the UART. */
void ForthEmit(char c)
{
  uint32_t mask, head;
  if (!InSlot) {
     Send(c);
     return;
  }
  mask = ForthMask();
  head = RingHead;
  if (head - RingTail < RING) {
     Ring[head % RING] = c;
     RingHead = head + 1;
  }
  else
     Dropped += 1;
  ForthUnmask(mask);
}

/* ForthNow: The tick and the cycles since it, read again if a tick fell between. */
uint32_t ForthNow(void)
{
  uint32_t time, phase;
  do {
     time = EDF_READ(EDFTIME);
     phase = EDF_READ(EDFPHASE);
  } while (EDF_READ(EDFTIME) != time);
  return time * TICK_US + phase * 1000 / SOC_KHZ;
}

void ForthBarrier(void)
{
  __asm volatile ("fence" ::: "memory");
}

/* ForthMemory: The SRAM, and in words the SoC's registers that Escapement Forth's I2C
** examples reach at the RP2350's addresses (fpga/soc.v): the chip's, from SYSINFO to
** PADS_BANK0, the UART, and the two I2C controllers. */
static int Within(uintptr_t address, size_t size, uintptr_t base, uintptr_t length)
{
  return address >= base && address - base < length && size <= length - (address - base);
}

int ForthMemory(uintptr_t address, size_t size, int write)
{
#ifdef EDF_UMODE
  /* All of the SRAM to read, the high half above the U-mode stack to write. */
  extern char _ustack_top[];
  if (Within(address,size,0x20000000u,0x10000u))
     return !write || Within(address,size,(uintptr_t)_ustack_top,
                             0x20010000u - (uintptr_t)_ustack_top);
#else
  extern char _stack_top[];
  (void)write;
  if (Within(address,size,0x20000000u,(uintptr_t)_stack_top - 0x20000000u))
     return 1;
#endif
  if (address % 4 != 0 || size != 4)
     return 0;
  return Within(address,size,0x40000000u,0x40000u) ||
         Within(address,size,UART_BASE,UART_SIZE) ||
         Within(address,size,0x40090000u,0x100) || Within(address,size,0x40098000u,0x100);
}

/* ForthBreak: A Ctrl-C received since the last asked, taken. On the console, the bytes
** that came meanwhile wait in Input for the next line. */
int ForthBreak(void)
{
  if (InSlot)
     return 0;
  Pump();
  Drain();
  if (Breaks == 0)
     return 0;
  Breaks -= 1;
  return 1;
}

/* The store: none; SAVE answers that it could not. */
const void *ForthStored(size_t *room)
{
  *room = 0;
  return 0;
}

int ForthStore(const void *const part[], const size_t size[], int parts)
{
  (void)part; (void)size; (void)parts;
  return 0;
}

uint32_t ForthBuild(void)
{
  return 0;
}

#ifdef EDF_UMODE
/* In U-mode, system calls (edf.h): the external interrupts held, the timer's not, which
** still ends a task at its budget. */
uint32_t ForthMask(void)
{
  return EDFUserMask();
}

void ForthUnmask(uint32_t mask)
{
  if (mask)
     EDFUserUnmask();
}
#else
uint32_t ForthMask(void)
{
  uint32_t status;
  __asm volatile ("csrrci %0, mstatus, 8" : "=r"(status) :: "memory");
  return status & 8;
}

void ForthUnmask(uint32_t mask)
{
  if (mask)
     __asm volatile ("csrsi mstatus, 8" ::: "memory");
}
#endif

/* OUTPUT, HIGH, LOW, TOGGLE ( mask -- ), PINS ( -- n ): The pins, as on the Pico, through
** SIO's registers: OUTPUT sets the pins of mask driven, FUNCSEL not needed on the SoC;
** PINS reads GPIO_IN, the pins driven and the board's inputs, its buttons (fpga/top.v).
** In U-mode the PMP keeps SIO from the Forth: a system call reaches it (edf.h). */
#define SIO_BASE      0xd0000000u
#define GPIO_IN       0x04u
#define GPIO_OUT_SET  0x18u
#define GPIO_OUT_CLR  0x20u
#define GPIO_OUT_XOR  0x28u
#define GPIO_OE_SET   0x38u

static uint32_t Sio(uint32_t reg, uint32_t value)
{
#ifdef EDF_UMODE
  return EDFUserPins(reg == GPIO_IN ? 0 : reg,value);
#else
  if (reg == GPIO_IN)
     return *(volatile uint32_t *)(SIO_BASE + GPIO_IN);
  *(volatile uint32_t *)(SIO_BASE + reg) = value;
  return 0;
#endif
}

static void POutput(Context *c, const Word *w) { (void)w; FORTH_NEED(c,1); (void)Sio(GPIO_OE_SET,(uint32_t)FORTH_POP(c)); }
static void PHigh(Context *c, const Word *w) { (void)w; FORTH_NEED(c,1); (void)Sio(GPIO_OUT_SET,(uint32_t)FORTH_POP(c)); }
static void PLow(Context *c, const Word *w) { (void)w; FORTH_NEED(c,1); (void)Sio(GPIO_OUT_CLR,(uint32_t)FORTH_POP(c)); }
static void PToggle(Context *c, const Word *w) { (void)w; FORTH_NEED(c,1); (void)Sio(GPIO_OUT_XOR,(uint32_t)FORTH_POP(c)); }

static void PPins(Context *c, const Word *w)
{
  (void)w;
  FORTH_ROOM(c,1);
  FORTH_PUSH(c,(Cell)Sio(GPIO_IN,0));
}

/* OVERRUNS ( -- n ): The releases of a slots' task the kernel skipped, its instance
** before not ended. DROPPED ( -- n ): The bytes the slots printed that the ring had no
** room for. */
static void POverruns(Context *c, const Word *w)
{
  (void)w;
  FORTH_ROOM(c,1);
  FORTH_PUSH(c,(Cell)Overruns);
}

static void PDropped(Context *c, const Word *w)
{
  (void)w;
  FORTH_ROOM(c,1);
  FORTH_PUSH(c,(Cell)Dropped);
}

/* MS ( n -- ): Waits n milliseconds, at the console alone, the slots run meanwhile. */
static void PMs(Context *c, const Word *w)
{
  uint32_t start = ForthNow(), wait;
  (void)w;
  if (!ForthOnConsole(c)) {
     c->Error = FORTH_ARGUMENT;
     return;
  }
  FORTH_NEED(c,1);
  if (FORTH_TOP(c) < 0 || FORTH_TOP(c) > 3600000) {
     c->Error = FORTH_ARGUMENT;
     return;
  }
  wait = (uint32_t)FORTH_POP(c) * 1000;
  while (ForthNow() - start < wait)
     if (ForthBreak()) {
        c->Error = FORTH_BREAK;
        return;
     }
}

/* SPEND ( us -- ): Holds the processor until the word's own time reaches n microseconds
** more, as the Pico's: at the console, n microseconds of the clock. */
static void PSpend(Context *c, const Word *w)
{
  uint32_t start = ForthNow(), wait, from;
  (void)w;
  FORTH_NEED(c,1);
  if (FORTH_TOP(c) < 0 || FORTH_TOP(c) > 1000000) {
     c->Error = FORTH_ARGUMENT;
     return;
  }
  wait = (uint32_t)FORTH_POP(c);
  if (ForthOnConsole(c)) {
     while (ForthNow() - start < wait)
        if (ForthBreak()) {
           c->Error = FORTH_BREAK;
           return;
        }
     return;
  }
  from = ForthOwnTime(c->Start,c->Excluded);
  while (ForthOwnTime(c->Start,c->Excluded) - from < wait)
     if (c->Budget != 0 && ForthOwnTime(c->Start,c->Excluded) > c->Budget) {
        c->Error = FORTH_BUDGET;
        return;
     }
}

#ifdef CHECK_FAULTS
/* CRASH ( addr -- ): Writes 0 at addr unchecked, for tools/check_forth.py --faults to
** make a word fault (make umode UEXTRA=-DCHECK_FAULTS). */
static void PCrash(Context *c, const Word *w)
{
  (void)w;
  FORTH_NEED(c,1);
  *(volatile uint32_t *)(uintptr_t)FORTH_POP(c) = 0;
}

/* HANG ( -- ): Never returns nor reaches NEXT, for --faults to have a slot's task cut
** at the kernel's budget. */
static void PHang(Context *c, const Word *w)
{
  (void)c;
  (void)w;
  for (;;)
     __asm volatile ("");
}
#endif

void ForthPlatformWords(void)
{
#ifdef CHECK_FAULTS
  ForthAddWord("crash",PCrash,0);
  ForthAddWord("hang",PHang,0);
#endif
  ForthAddWord("overruns",POverruns,0);
  ForthAddWord("dropped",PDropped,0);
  ForthAddWord("ms",PMs,0);
  ForthAddWord("spend",PSpend,0);
  ForthAddWord("output",POutput,0);
  ForthAddWord("high",PHigh,0);
  ForthAddWord("low",PLow,0);
  ForthAddWord("toggle",PToggle,0);
  ForthAddWord("pins",PPins,0);
  SlotsWords();
}

static void SlotTask(void *argument)
{
  int period = (int)(intptr_t)argument;
  InSlot += 1;
  (void)SlotsRun(period);
  InSlot -= 1;
  OSEndTask();
}

static UINT8 Overrun(void *argument)
{
  (void)argument;
  Overruns += 1;
  return OS_OVERRUN_CONTINUE;
}

#ifdef EDF_UMODE
static uint32_t FaultsSeen;

/* Hex: n in hexadecimal, whatever BASE is. */
static void Hex(uint32_t n)
{
  int i;
  ForthPrintText("0x");
  for (i = 28; i >= 0; i -= 4)
     Send("0123456789abcdef"[n >> i & 15]);
}

/* Faulted: The kernel's hook, in M-mode, interrupts off, at each fault from U-mode. In a
** slot, the word that ran stopped, as after a restart of the core; SlotsRestarted also
** forgets which words the slots below were running, so that a restart then would stop
** none of them, the one cost. */
static void Faulted(UINT32 done)
{
  if ((done & 31) != 0) {
     SlotsRestarted();
     if (InSlot > 0)
        InSlot -= 1;
  }
}

/* Spent: The kernel's budget hook, in M-mode, interrupts off: a slot's task spent the
** kernel's budget, half its period, so that it ends before its deadline. Its word, stuck
** where the Forth's own check at NEXT never comes, a loop of C, is stopped as after a
** fault. */
static volatile uint32_t Cuts;
static uint32_t CutsSeen;

static UINT8 Spent(void *argument)
{
  (void)argument;
  Cuts += 1;
  SlotsRestarted();
  if (InSlot > 0)
     InSlot -= 1;
  return OS_OVERRUN_CONTINUE;
}

/* Faults: The faults and the cuts since the console last looked, said. */
static void Faults(void)
{
  uint32_t count = EDFUserFault.Count;
  if (Cuts != CutsSeen) {
     CutsSeen = Cuts;
     ForthPrintText("\na slot's task spent half its period, its word stopped\n");
  }
  if (count == FaultsSeen)
     return;
  FaultsSeen = count;
  ForthPrintText("\nfault ");
  Hex(EDFUserFault.Cause);
  ForthPrintText(" at ");
  Hex(EDFUserFault.Pc);
  ForthPrintText((EDFUserFault.Done & 31) != 0 ? " in a slot, its word stopped\n"
                                                : " at the console\n");
}
#endif

/* Console: The idle loop: a line edited as on the Pico, then interpreted. With EDF_UMODE,
** after a fault at the console too, its argument then not 0. */
static void Console(void *restarted)
{
  uint32_t length = 0;
  char last = 0;
#ifdef EDF_UMODE
  InSlot = 0;
  if (restarted) {
     Faults();
     ForthInterpret("abort");   /* its error empties the stacks and undoes a definition */
     Send('\n');
  }
  else
#endif
  ForthPrintText("\nEscapement Forth\n");
  for (;;) {
     char c;
#ifdef EDF_UMODE
     Faults();
#endif
     Pump();
     if (InputTail == InputHead) {
        Drain();
        continue;
     }
     c = (char)Input[InputTail++ % INPUT];
     if (c == '\n' && last == '\r') {   /* the second half of CR LF */
        last = 0;
        continue;
     }
     if (c == BREAK_CHAR) {   /* for the word before, done, or none, and the line typed */
        if (Breaks > 0)
           Breaks -= 1;
        if (length > 0)
           ForthPrintText(" ^C\n");
        length = 0;
        last = 0;
        continue;
     }
     last = c;
     if (c == '\r' || c == '\n') {
        Line[length] = 0;
        Send(' ');
        ForthInterpret(Line);
        Drain();
        length = 0;
     }
     else if (c == 0x08 || c == 0x7F) {
        if (length > 0) {
           length -= 1;
           ForthPrintText("\b \b");
        }
     }
     else if (length < FORTH_LINE - 1 && c >= ' ') {
        Line[length++] = c;
        Send(c);
     }
  }
}

#ifdef EDF_UMODE
/* ConsoleStub: Where the console goes after a fault, in U-mode: its stack again. */
__asm(".p2align 2\n"
      "ConsoleStub:\n"
      "  la   sp, _ustack_top\n"
      "  li   a0, 1\n"
      "  j    Console\n");
void ConsoleStub(void);

static void Idle(void)
{
  EDFEnterUser(Console,0);
}

/* The PMP (docs/umode.md): region 1 the high half, RW; region 2 the low half, R and X;
** region 3 the peripherals, 1 MiB, RW. R in bit 2 and X in bit 0, as the core reads
** them (the RP2350's erratum E6). */
static void Protect(void)
{
  __asm volatile ("csrw pmpaddr1, %0" :: "r"((0x20008000u | (0x8000 / 2 - 1)) >> 2));
  __asm volatile ("csrw pmpaddr2, %0" :: "r"((0x20000000u | (0x8000 / 2 - 1)) >> 2));
  __asm volatile ("csrw pmpaddr3, %0" :: "r"((0x40000000u | (0x100000 / 2 - 1)) >> 2));
  __asm volatile ("csrs pmpcfg0, %0" :: "r"(0x1eu << 8 | 0x1du << 16 | 0x1eu << 24));
}
#define SLOT_TASK EDF_USER_TASK(SlotTask)
#else
#define SLOT_TASK SlotTask
#endif

#ifndef EDF_UMODE
static void ConsoleIdle(void)
{
  Console(0);
}
#endif

int main(void)
{
  int i;
  ForthInit();
  for (i = 0; i < SLOT_PERIODS; i += 1)
     if (!OSCreateTask(SLOT_TASK,0,(INT32)(SlotPeriod[i] / TICK_US),
                       (INT32)(SlotPeriod[i] / TICK_US),(void *)(intptr_t)i))
        for (;;);
  OSSetOverrunHook(Overrun);
#ifdef EDF_UMODE
  for (i = 0; i < SLOT_PERIODS; i += 1)
     if (!OSSetBudget(i,SlotPeriod[i] / 2 / TICK_US))
        for (;;);
  OSSetBudgetHook(Spent);
  extern char _ustack_top[];
  Protect();
  EDFSetUserStack(_ustack_top);
  EDFUserStub = ConsoleStub;
  EDFUserFaultHook = Faulted;
  _OSIdleHook = Idle;
#else
  _OSIdleHook = ConsoleIdle;
#endif
  return OSStartMultitasking(NULL,NULL);
}
