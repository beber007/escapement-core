/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The SoC's PWM (fpga/soc_pwm.v), the RP2350's, from an image without the kernel:
** taken out of reset, slice 4 set for a period of 1,000 of the SoC's cycles, its
** channel B given to GPIO 25, the board's led 1, by IO_BANK0's FUNCSEL. The wraps are
** taken on PWM_IRQ_WRAP_0, line 8, and timed with mcycle; the pin is read back through
** SIO's GPIO_IN, many times over, for the share of the time it is high: a quarter,
** three quarters, a quarter again once inverted, then none once the pin is SIO's again.
** It ends with the led at a tenth, dim, the slice running on.
**
** Results: the marker 0x50574D20, written last, the wraps taken, a bit a failed check,
** 0 when all pass, then the cycles of six periods, 6,000, and the three shares in
** thousandths. It prints a line too. For the SoC only (make -C sw/edf fpga):
**
**   fpga/build-sim/soc_sim build-fpga/PwmCheck.elf --cycles 600000 --dump Results 7 \
**       --gpio-log pwm.log
**   tools/check_gpio.py pwm.log --blink 25:5.3333:48 --skip 4000
**
** The log then has GPIO 25 high 100 cycles of every 1,000 at its end, 5.33 us of 53.33.
*/
#define IO_INTERRUPTS
#include "io.h"
#include "uart.h"

#define SLICE    4
#define PIN      25
#define PERIOD   1000u                  /* cycles of the SoC */
#define SAMPLES  3000

volatile UINT32 Results[7];
static volatile UINT32 Wraps, Other;
static volatile UINT32 At[8];

static void Text(const char *s) { while (*s) UartPut(*s++); }

static void Number(UINT32 v)
{
  char digits[10];
  int n = 0;
  do {
     digits[n++] = (char)('0' + v % 10);
     v /= 10;
  } while (v);
  while (n)
     UartPut(digits[--n]);
}

void IoInterrupt(UINT32 line)
{
  if (line != IRQ_PWM_WRAP || REG(PWM_INTS) != 1u << SLICE) {
     Other += 1;
     for (;;);
  }
  REG(PWM_INTR) = 1u << SLICE;
  if (Wraps < 8)
     At[Wraps] = IoCycles();
  Wraps += 1;
}

static UINT32 failed;

static void Expect(int ok, int bit)
{
  if (!ok)
     failed |= 1u << bit;
}

/* Share: The thousandths of SAMPLES reads of the pin that found it high. The reads
** are 7 cycles apart or so, which no period of 1,000 falls in step with. */
static UINT32 Share(void)
{
  UINT32 high = 0;
  int i;
  for (i = 0; i < SAMPLES; i++)
     high += REG(GPIO_IN) >> PIN & 1;
  return high * 1000 / SAMPLES;
}

static int Near(UINT32 value, UINT32 want, UINT32 by)
{
  return value + by >= want && value <= want + by;
}

int main(void)
{
  UINT32 share;
  IoStart();
  IoEnable(IRQ_PWM_WRAP);

  /* Held in reset, as the RP2350's: nothing kept. Then let go. */
  REG(PWM_TOP(SLICE)) = 5;
  Expect(REG(PWM_TOP(SLICE)) == 0, 0);
  REG(RESETS + ALIAS_CLR) = RESET_PWM;
  while ((REG(RESETS_DONE) & RESET_PWM) == 0);
  Expect(REG(PWM_TOP(SLICE)) == 0xffff && REG(PWM_DIV(SLICE)) == 0x10, 1);

  /* A count a cycle of the SoC: DIV counts the RP2350's 150 MHz. */
  REG(PWM_DIV(SLICE)) = 150000u / SOC_KHZ << 4;
  REG(PWM_TOP(SLICE)) = PERIOD - 1;
  REG(PWM_CC(SLICE)) = PERIOD / 4 << 16;
  REG(IO_CTRL(PIN)) = FUNCSEL_PWM;
  REG(PWM_INTE + ALIAS_SET) = 1u << SLICE;
  REG(PWM_CSR(SLICE) + ALIAS_SET) = 1;
  Expect(REG(PWM_EN) == 1u << SLICE, 2);

  /* Eight wraps, a period apart. */
  while (Wraps < 8);
  REG(PWM_INTE + ALIAS_CLR) = 1u << SLICE;
  Results[3] = At[7] - At[1];
  Expect(Near(At[7] - At[1], 6 * PERIOD, 12), 3);

  /* The pin: a quarter of the time high, then three, then inverted. */
  share = Share();
  Results[4] = share;
  Expect(Near(share, 250, 30), 4);
  REG(PWM_CC(SLICE)) = 3 * PERIOD / 4 << 16;
  IoWait(200);
  share = Share();
  Results[5] = share;
  Expect(Near(share, 750, 30), 5);
  REG(PWM_CSR(SLICE) + ALIAS_SET) = 8;                 /* B_INV */
  share = Share();
  Results[6] = share;
  Expect(Near(share, 250, 30), 6);
  REG(PWM_CSR(SLICE) + ALIAS_CLR) = 8;

  /* The pin given back to SIO, which drives nothing: low. */
  REG(IO_CTRL(PIN)) = FUNCSEL_SIO;
  IoWait(20);
  Expect(Share() == 0, 7);
  Expect(Other == 0 && IoFaults == 0, 8);

  /* Left running at a tenth: the led dim. */
  REG(PWM_CC(SLICE)) = PERIOD / 10 << 16;
  REG(IO_CTRL(PIN)) = FUNCSEL_PWM;

  Results[1] = Wraps;
  Results[2] = failed;
  Text(failed ? "pwm FAILED, " : "pwm ok, ");
  Number(Results[3]);
  Text(" cycles for 6 periods, high ");
  Number(Results[4]);
  Text(", ");
  Number(Results[5]);
  Text(" and ");
  Number(Results[6]);
  Text(" thousandths\r\n");
  while ((UART_FR & (UART_FR_TXFE | UART_FR_BUSY)) != UART_FR_TXFE);   /* the line sent */
  Results[0] = 0x50574D20u;
  for (;;);
}
