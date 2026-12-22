/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Escapement Forth (github.com/beber007/escapement-forth) on the board's SoC (fpga/):
** its sources as they are, over Escapement's kernel on Xh3edf and the SoC's UART.
**
** One core: the console is the idle loop, as in the Forth's web page (web/platform_web.c),
** and the slots' tasks, one a period as in its pico/main.c, preempt it. A word that runs
** past its budget is cut at NEXT, as on the Pico; one that never reaches NEXT, a word of
** C stuck, holds the core: there is no second core here to restart the first.
**
** Time: the SoC's clock is SOC_KHZ, 18.75 MHz unless fpga/clock.mk says otherwise, and
** the kernel's tick XH3EDF_TICK_CYCLES, a whole number of microseconds, 8 by default;
** ForthNow counts microseconds from the tick and its phase.
**
** With ESCAPEMENT_UMODE (make umode, docs/umode.md), the console and the slots' tasks
** run in U-mode, the PMP keeping them to the SRAM's last UDATA bytes, the SDRAM and the
** peripherals for writes (forth_u.ld); the dictionary lies in the SDRAM, at the Forth's
** own sizes, the Pico's. A word that faults stops there: in a slot, the kernel ends the
** task and the word is stopped, its error FORTH_STALLED; at the console, the interpreter
** starts again, its stacks emptied, after a line that says the fault. A slot's task has
** a kernel budget too, half its period, which stops a word of C stuck there the same
** way.
*/
#include "Escapement.h"
#include "../edf/uart.h"
#include "forth.h"
#include "forth_platform.h"
#include "slots.h"

#ifndef SOC_KHZ
#define SOC_KHZ       18750        /* the SoC's clock, fpga/clock.mk */
#endif
#define TICK_US       (XH3EDF_TICK_CYCLES * 1000 / SOC_KHZ)
#define BREAK_CHAR    0x03         /* Ctrl-C */
/* The two requests of escapement-forth's web page the console answers, and what marks the
** answer, as on the Pico (pico/console.c). */
#define ASK_PINS      0x05
#define ASK_SLOTS     0x06
#define FRAME_START   0x1E
#define FRAME_END     0x1F
#define BOOT_WAIT     2000000u     /* us for a Ctrl-C to skip BOOT, as on the Pico */
#define INPUT         256u         /* bytes received, not yet read by the console */
#define RING          256u         /* what the slots print, as the Pico keeps it */

#if XH3EDF_TICK_CYCLES * 1000 % SOC_KHZ != 0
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
#define EDFPHASE 0xbce   /* docs/xh3edf.md; Escapement's kernel does not read it */
uint32_t ForthNow(void)
{
  uint32_t time, phase;
  do {
     time = _OSXh3edfRead(XH3EDF_EDFTIME);
     phase = _OSXh3edfRead(EDFPHASE);
  } while (_OSXh3edfRead(XH3EDF_EDFTIME) != time);
  return time * TICK_US + phase * 1000 / SOC_KHZ;
}

void ForthBarrier(void)
{
  __asm volatile ("fence" ::: "memory");
}

/* ForthMemory: The SRAM, and in words the SoC's registers that Escapement Forth's I2C
** examples reach at the RP2350's addresses (fpga/soc.v): the chip's, from SYSINFO to
** PADS_BANK0, IO_BANK0 and its interrupts among them, the UART, and the two I2C
** controllers; and SPI0 and the PWM, each with its atomic aliases, for words that
** drive them. */
static int Within(uintptr_t address, size_t size, uintptr_t base, uintptr_t length)
{
  return address >= base && address - base < length && size <= length - (address - base);
}

int ForthMemory(uintptr_t address, size_t size, int write)
{
  extern char _OSStackGuard[], _OSStackGuardEnd[];
  /* The stack's guard, region 0 of the PMP: an access faults, in M-mode too. */
  if (address < (uintptr_t)_OSStackGuardEnd && address + size > (uintptr_t)_OSStackGuard)
     return 0;
#ifdef ESCAPEMENT_UMODE
  /* The rest of the SRAM to read, the U-mode region above the U-mode stack to write, and the
  ** SDRAM's first 16 MiB, region 3. */
  extern char _ustack_top[];
  if (Within(address,size,0x20000000u,0x10000u))
     return !write || Within(address,size,(uintptr_t)_ustack_top,
                             0x20010000u - (uintptr_t)_ustack_top);
  if (Within(address,size,0x11000000u,0x1000000u))
     return 1;
#else
  extern char _OSEndRAM[];
  (void)write;
  if (Within(address,size,0x20000000u,(uintptr_t)_OSEndRAM - 0x20000000u))
     return 1;
#endif
  if (address % 4 != 0 || size != 4)
     return 0;
  return Within(address,size,0x40000000u,0x40000u) ||
         Within(address,size,UART_BASE,UART_SIZE) ||
         Within(address,size,0x40090000u,0x100) || Within(address,size,0x40098000u,0x100) ||
         Within(address,size,0x40080000u,0x4000u) || Within(address,size,0x400a8000u,0x4000u);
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

/* The store of SAVE: the flash's last 128 KiB, read through the XIP, written through
** QMI's direct mode (fpga/soc_qmi.v) as the pico-sdk's flash functions drive it, the
** console in U-mode reaching both through PMP region 3. While the direct mode is on the
** XIP answers ERROR, so nothing reads it: the image runs from the SRAM. As on the Pico
** (escapement-forth, pico/store.c), the first page, which holds the header, is written
** last, so that a reset meanwhile leaves the store empty. */
#define STORE_OFFSET  0xfe0000u
#define STORE_ROOM    0x20000u
#define XIP_BASE      0x10000000u
#define PAGE          256u
#define SECTOR        4096u
#define QMI_CSR       0x400d0000u
#define QMI_TX        0x400d0004u
#define QMI_RX        0x400d0008u
#define CSR_EN        0x1u
#define CSR_BUSY      0x2u
#define CSR_CS        0x4u
#define CSR_TXFULL    0x400u
#define TX_NOPUSH     0x100000u
#define QMI(a)        (*(volatile uint32_t *)(a))

typedef char Fits[24 + FORTH_WORDS * sizeof(Word) + FORTH_CODE * sizeof(Cell) + FORTH_NAMES
                  <= STORE_ROOM ? 1 : -1];

static uint8_t First[PAGE], Page[PAGE];
static int Stuck;   /* the flash stayed busy: the store failed */

static void Out(uint32_t byte)
{
  while (QMI(QMI_CSR) & CSR_TXFULL)
     ;
  QMI(QMI_TX) = byte;
}

/* Spi: A command, its address if it has one, then n bytes out; the last pushed, read
** back, if keep. */
static uint8_t Spi(uint8_t command, int address, uint32_t at, const uint8_t *data, size_t n,
                   int keep)
{
  size_t i;
  QMI(QMI_CSR) = CSR_EN | CSR_CS;
  Out(command | TX_NOPUSH);
  if (address) {
     Out((at >> 16 & 0xff) | TX_NOPUSH);
     Out((at >> 8 & 0xff) | TX_NOPUSH);
     Out((at & 0xff) | TX_NOPUSH);
  }
  for (i = 0; i < n; i += 1)
     Out(data[i] | (keep && i == n - 1 ? 0 : TX_NOPUSH));
  while (QMI(QMI_CSR) & CSR_BUSY)
     ;
  QMI(QMI_CSR) = CSR_EN;
  return keep ? (uint8_t)QMI(QMI_RX) : 0;
}

/* Write: An erase or a page programmed, the write enabled before, the flash's status
** polled till it is done, or for some seconds, past which the flash is Stuck and the
** rest of the store skipped. */
static void Write(uint8_t command, uint32_t at, const uint8_t *data, size_t n)
{
  static const uint8_t zero = 0;
  uint32_t polls = 0;
  if (Stuck)
     return;
  Spi(0x06,0,0,0,0,0);
  Spi(command,1,at,data,n,0);
  while (Spi(0x05,0,0,&zero,1,1) & 1)
     if (++polls == 1000000u) {
        Stuck = 1;
        return;
     }
}

static void Leave(void)
{
  QMI(QMI_CSR) = CSR_EN;
}

static void Enter(void)
{
  QMI(QMI_CSR) = 0;
}

/* ForthBuild: The sum of the image's code and constants, from the SRAM's start to
** _etext (forth_u.ld). */
uint32_t ForthBuild(void)
{
  extern const uint8_t _etext[];
  const uint8_t *p = (const uint8_t *)0x20000000u;
  uint32_t sum = 2166136261u;
  for (; p < _etext; p += 1)
     sum = (sum ^ *p) * 16777619u;
  return sum;
}

const void *ForthStored(size_t *room)
{
  Enter();
  *room = STORE_ROOM;
  return (const void *)(XIP_BASE + STORE_OFFSET);
}

/* Put: A byte into the page it falls in, the first kept for last, each other programmed
** once full; the sum of what is programmed kept, the first page's apart. */
static void Put(size_t at, uint8_t byte, uint32_t sum[2])
{
  uint8_t *page = at < PAGE ? First : Page;
  page[at % PAGE] = byte;
  sum[at >= PAGE] = (sum[at >= PAGE] ^ byte) * 16777619u;
  if (at >= PAGE && at % PAGE == PAGE - 1)
     Write(0x02,STORE_OFFSET + at - (PAGE - 1),Page,PAGE);
}

static uint32_t Read(size_t from, size_t to)
{
  const volatile uint8_t *stored = (const volatile uint8_t *)(XIP_BASE + STORE_OFFSET);
  uint32_t sum = 2166136261u;
  for (; from < to; from += 1)
     sum = (sum ^ stored[from]) * 16777619u;
  return sum;
}

int ForthStore(const void *const part[], const size_t size[], int parts)
{
  uint32_t sum[2] = {2166136261u, 2166136261u};
  size_t total = 0, at = 0, i, j, first, erase;
  int k, stored;
  for (k = 0; k < parts; k += 1)
     total += size[k];
  if (total > STORE_ROOM)
     return 0;
  first = total < PAGE ? total : PAGE;
  Stuck = 0;
  Leave();
  erase = total == 0 ? SECTOR : (total + SECTOR - 1) / SECTOR * SECTOR;
  for (i = 0; i < erase; i += SECTOR)
     Write(0x20,STORE_OFFSET + i,0,0);
  /* A word at a time where the part is of words: a variable a slot writes meanwhile is
  ** stored whole, as it was before or after. */
  for (k = 0; k < parts; k += 1) {
     const uint8_t *from = part[k];
     for (i = 0; i < size[k]; ) {
        if ((uintptr_t)(from + i) % 4 == 0 && size[k] - i >= 4) {
           uint32_t word = *(const volatile uint32_t *)(from + i);
           for (j = 0; j < 4; j += 1)
              Put(at++,(uint8_t)(word >> (8 * j)),sum);
           i += 4;
        }
        else
           Put(at++,from[i++],sum);
     }
  }
  if (at > PAGE && at % PAGE != 0) {
     for (j = at % PAGE; j < PAGE; j += 1)
        Page[j] = 0xff;
     Write(0x02,STORE_OFFSET + at - at % PAGE,Page,PAGE);
  }
  Enter();
  stored = Read(PAGE < total ? PAGE : total,total) == sum[1];
  if (stored && total > 0) {
     for (j = first; j < PAGE; j += 1)
        First[j] = 0xff;
     Leave();
     Write(0x02,STORE_OFFSET,First,PAGE);
     Enter();
     stored = Read(0,first) == sum[0];
     if (!stored) {
        Leave();
        Write(0x20,STORE_OFFSET,0,0);
        Enter();
     }
  }
  else if (stored)   /* emptied: the header's room erased */
     for (i = 0; i < PAGE; i += 1)
        stored &= ((const volatile uint8_t *)(XIP_BASE + STORE_OFFSET))[i] == 0xff;
  return stored && !Stuck;
}

#ifdef ESCAPEMENT_UMODE
/* In U-mode, system calls (OSUserCall): the external interrupts held, the timer's not,
** which still ends a task at its budget. */
uint32_t ForthMask(void)
{
  return OSUserMask();
}

void ForthUnmask(uint32_t mask)
{
  if (mask)
     OSUserUnmask();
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
** In U-mode the PMP keeps SIO from the Forth: a system call reaches it. */
#define SIO_BASE      0xd0000000u
#define GPIO_IN       0x04u
#define GPIO_OUT_SET  0x18u
#define GPIO_OUT_CLR  0x20u
#define GPIO_OUT_XOR  0x28u
#define GPIO_OE_SET   0x38u

static uint32_t Sio(uint32_t reg, uint32_t value)
{
#ifdef ESCAPEMENT_UMODE
  return reg == GPIO_IN ? OSUserReadPins() : OSUserWritePins(reg,value);
#else
  if (reg == GPIO_IN)
     return *(volatile uint32_t *)(SIO_BASE + GPIO_IN);
  *(volatile uint32_t *)(SIO_BASE + reg) = value;
  return 0;
#endif
}

/* The pins OUTPUT drove: nothing here undoes it, and in U-mode GPIO_OE cannot be read. A
** slot's word may preempt the console's: one instruction, amoor.w. */
static uint32_t Driven;

static void POutput(Context *c, const Word *w)
{
  uint32_t mask;
  (void)w;
  FORTH_NEED(c,1);
  mask = (uint32_t)FORTH_POP(c);
  (void)Sio(GPIO_OE_SET,mask);
  (void)__atomic_fetch_or(&Driven,mask,__ATOMIC_RELAXED);
}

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

/* SlotTask: A user task ends by its return, where OSEndTask faults. */
static void SlotTask(void *argument)
{
  int period = (int)(intptr_t)argument;
  InSlot += 1;
  (void)SlotsRun(period);
  InSlot -= 1;
#ifndef ESCAPEMENT_UMODE
  OSEndTask();
#endif
}

static UINT8 Overrun(void *argument)
{
  (void)argument;
  Overruns += 1;
  return OS_OVERRUN_CONTINUE;
}

#ifdef ESCAPEMENT_UMODE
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
static void Faulted(INT32 slot)
{
  if (slot >= 0) {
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
  uint32_t count = OSUserFault.Count;
  if (Cuts != CutsSeen) {
     CutsSeen = Cuts;
     ForthPrintText("\na slot's task spent half its period, its word stopped\n");
  }
  if (count == FaultsSeen)
     return;
  FaultsSeen = count;
  ForthPrintText("\nfault ");
  Hex(OSUserFault.Cause);
  ForthPrintText(" at ");
  Hex(OSUserFault.Address);
  ForthPrintText(OSUserFault.Slot >= 0 ? " in a slot, its word stopped\n"
                                       : " at the console\n");
}
#endif

/* Frame: Answers a page's request, the pins the words drive or the slots, between
** FRAME_START and FRAME_END, apart from the text, as on the Pico. */
static void Frame(char c)
{
  Send(FRAME_START);
  if (c == ASK_PINS) {
     ForthPrintText("p ");
     ForthPrintNumber((Cell)(Sio(GPIO_IN,0) & Driven));
  }
  else {
     ForthPrintText("s ");
     SlotsReport();
  }
  Send(FRAME_END);
}

/* Console: The idle loop: a line edited as on the Pico, then interpreted. With
** ESCAPEMENT_UMODE, after a fault at the console too, its argument then not 0. */
static void Console(void *restarted)
{
  uint32_t length = 0;
  char last = 0;
#ifdef ESCAPEMENT_UMODE
  InSlot = 0;
  if (restarted) {
     Faults();
     ForthInterpret("abort");   /* its error empties the stacks and undoes a definition */
     Send('\n');
  }
  else
#endif
  ForthPrintText("\nEscapement Forth\n");
  /* A word BOOT, saved, runs at a cold start, unless a Ctrl-C comes within BOOT_WAIT, as
  ** on the Pico (escapement-forth's pico/console.c): one that stops the console would
  ** otherwise hold it at every start. */
  if (!restarted && ForthFind("boot",4) != NULL) {
     uint32_t start = ForthNow();
     int skipped = 0;
     ForthPrintText("boot, Ctrl-C to skip\n");
     while (!skipped && ForthNow() - start < BOOT_WAIT) {
        Pump();
        skipped = Breaks > 0;
     }
     InputTail = InputHead;   /* what was typed meanwhile dropped */
     Breaks = 0;
     if (!skipped) {
        Send(' ');
        ForthInterpret("boot");
        Drain();
     }
  }
  for (;;) {
     char c;
#ifdef ESCAPEMENT_UMODE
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
     if (c == ASK_PINS || c == ASK_SLOTS) {
        Frame(c);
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

#ifdef ESCAPEMENT_UMODE
/* Idle: The console, the kernel's idle code in U-mode; again after a fault there, its
** stack emptied, again then 1. */
static void Idle(UINT32 again)
{
  Console((void *)(uintptr_t)again);
}

/* User: What U-mode may write (docs/umode.md): the SRAM's last UDATA bytes, 4 KiB of
** stack first (forth_u.ld), and all below 0x80000000 but the rest of the SRAM: the XIP,
** for SAVE's store (it answers a write ERROR), the SDRAM and the peripherals. */
static BOOL User(void)
{
  extern char _OSEndRAM[], _ustack_top[];
  return OSSetUserMemory(_OSEndRAM,UDATA,(UINT32)(_ustack_top - _OSEndRAM)) &&
         OSSetUserDevices(0,0x80000000u) && OSSetUserIdle(Idle);
}
#define SLOT_TASK OS_USER_TASK(SlotTask)
#else
#define SLOT_TASK SlotTask
#endif

#ifndef ESCAPEMENT_UMODE
static void ConsoleIdle(void)
{
  Console(0);
}
#endif

int main(void)
{
  int i;
#ifdef ESCAPEMENT_UMODE
  /* The Forth's data, out of the .bss the kernel's start clears (forth_u.ld). */
  extern UINT32 _ubss[], _eubss[];
  volatile UINT32 *p;
  for (p = _ubss; p < _eubss; p += 1)
     *p = 0;
#endif
  OSInitializeSystemClocks();
  ForthInit();
#ifdef ESCAPEMENT_UMODE
  if (!User())   /* first: without its stack, the kernel refuses a user task */
     for (;;);
#endif
  for (i = 0; i < SLOT_PERIODS; i += 1)
     if (!OSCreateTask(SLOT_TASK,0,(INT32)(SlotPeriod[i] / TICK_US),
                       (INT32)(SlotPeriod[i] / TICK_US),(void *)(intptr_t)i))
        for (;;);
  OSSetOverrunHook(Overrun);
#ifdef ESCAPEMENT_UMODE
  for (i = 0; i < SLOT_PERIODS; i += 1)
     if (!OSSetBudget(i,SlotPeriod[i] / 2 / TICK_US))
        for (;;);
  OSSetBudgetHook(Spent);
  OSSetUserFaultHook(Faulted);
#else
  _OSIdleHook = ConsoleIdle;
#endif
  return OSStartMultitasking(NULL,NULL);
}
