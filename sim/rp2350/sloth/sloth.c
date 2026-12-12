/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The task of the Sloth floor, and the idle loop it interrupts: those of Escapement's
** LatencyPico2.c (v0.2.0-rc1), its Results the same, so that sim/rp2350/tb reads them.
** The task also acknowledges its alarm and arms the next, 1000 us on, which the kernel's
** round does in Escapement. The image runs on clk_ref, a TIMER0 tick every 150 cycles,
** as at 150 MHz on the PLL.
*/
#include <stdint.h>

#define REG(a)          (*(volatile uint32_t *)(a))
#define RESETS_CLR      REG(0x40020000 + 0x3000)
#define RESETS_TIMER0   (1u << 23)
#define TICKS_T0_CTRL   REG(0x40108018)
#define TICKS_T0_CYCLES REG(0x4010801c)
#define TIMER_ALARM0    REG(0x400b0010)
#define TIMER_TIMERAWL  REG(0x400b0028)
#define TIMER_INTR      REG(0x400b003c)
#define TIMER_INTE_SET  REG(0x400b0040 + 0x2000)
#define PERIOD_US       1000
#define SKIPPED         10

#define CYCLES() __extension__ ({ uint32_t c; \
           __asm volatile ("csrr %0, mcycle" : "=r"(c) :: "memory"); c; })

volatile struct {
  uint32_t Count, Sum, Min, Max, Last;
} Results = {0, 0, 0xFFFFFFFF, 0, 0};

static volatile uint32_t IdleStamp;
static uint32_t NextAlarm;

void LatencyTask(void);
void (*const handlers[1])(void) = {LatencyTask};

/* LatencyTask: The cycles since the idle loop's last stamp, counted, as in LatencyPico2. */
void LatencyTask(void)
{
  uint32_t latency = CYCLES() - IdleStamp;
  Results.Last = latency;
  Results.Count += 1;
  if (Results.Count > SKIPPED) {
     Results.Sum += latency;
     if (latency < Results.Min)
        Results.Min = latency;
     if (latency > Results.Max)
        Results.Max = latency;
  }
  TIMER_INTR = 1;
  NextAlarm += PERIOD_US;
  TIMER_ALARM0 = NextAlarm;
}

/* Stamp: The idle loop, as LatencyPico2's. */
void Stamp(void)
{
  while (1)
     IdleStamp = CYCLES();
}

int main(void)
{
  __asm volatile ("csrw mcountinhibit, zero");
  RESETS_CLR = RESETS_TIMER0;
  TICKS_T0_CYCLES = 150;
  TICKS_T0_CTRL = 1;
  NextAlarm = TIMER_TIMERAWL + PERIOD_US;
  TIMER_ALARM0 = NextAlarm;
  TIMER_INTE_SET = 1;
  __asm volatile ("csrs 0xbe0, %0" :: "r"(1u << 16));   /* meiea: IRQ 0, TIMER0_IRQ_0 */
  __asm volatile ("csrs mie, %0" :: "r"(1u << 11));     /* meie */
  __asm volatile ("csrsi mstatus, 8");                   /* mie */
  Stamp();
  return 0;
}
