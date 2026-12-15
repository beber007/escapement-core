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
** Time: the SoC runs at 12.5 MHz and the kernel's tick is 125 cycles, 10 us
** (EDF_TICK_CYCLES); ForthNow counts microseconds from the tick and its phase.
*/
#include "Escapement.h"
#include "edf.h"
#include "uart.h"
#include "forth.h"
#include "forth_platform.h"
#include "slots.h"

#define CORE_MHZ_X10  125          /* the SoC's clock, in tenths of a MHz */
#define TICK_US       (EDF_TICK_CYCLES * 10 / CORE_MHZ_X10)
#define BREAK_CHAR    0x03         /* Ctrl-C */
#define INPUT         256u         /* bytes received, not yet read by the console */
#define RING          256u         /* what the slots print, as the Pico keeps it */

#if EDF_TICK_CYCLES * 10 % CORE_MHZ_X10 != 0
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
  return time * TICK_US + phase * 10 / CORE_MHZ_X10;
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
  extern char _stack_top[];
  (void)write;
  if (Within(address,size,0x20000000u,(uintptr_t)_stack_top - 0x20000000u))
     return 1;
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

void ForthPlatformWords(void)
{
  ForthAddWord("overruns",POverruns,0);
  ForthAddWord("dropped",PDropped,0);
  ForthAddWord("ms",PMs,0);
  ForthAddWord("spend",PSpend,0);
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

/* Console: The idle loop: a line edited as on the Pico, then interpreted. */
static void Console(void)
{
  uint32_t length = 0;
  char last = 0;
  ForthPrintText("\nEscapement Forth\n");
  for (;;) {
     char c;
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

int main(void)
{
  int i;
  ForthInit();
  for (i = 0; i < SLOT_PERIODS; i += 1)
     if (!OSCreateTask(SlotTask,0,(INT32)(SlotPeriod[i] / TICK_US),
                       (INT32)(SlotPeriod[i] / TICK_US),(void *)(intptr_t)i))
        for (;;);
  OSSetOverrunHook(Overrun);
  _OSIdleHook = Console;
  return OSStartMultitasking(NULL,NULL);
}
