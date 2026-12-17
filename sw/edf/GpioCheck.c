/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The pins' interrupts of the SoC (fpga/soc_io.v), IO_BANK0's as on the RP2350, taken on
** IO_IRQ_BANK0, line 21, by an image without the kernel. GPIO 2, which the image
** drives and reads back as a pad does, gives the events: a rising edge enabled, a
** falling edge not enabled, both edges ten times over, a high level, which the handler
** must disable to end, and INTF, an event forced on GPIO 3. Then the image waits
** GpioWait milliseconds for FIRE1, GPIO 10, and counts its edges: a finger on the
** board, --pins-at in the simulation.
**
** Results: the marker 0x4750494F, written last, the interrupts taken, a bit a failed
** check, 0 when all pass, then the interrupts of GPIO 10. It prints a line too. For the
** SoC only (make -C sw/edf fpga):
**
**   fpga/build-sim/soc_sim build-fpga/GpioCheck.elf --cycles 700000 --set GpioWait 20 \
**       --pins-at 200000 0x400 --pins-at 300000 0 --dump Results 4
**
** which must end with 15 interrupts, 13 of GPIO 2 and 3 and 2 of the button, 0, and 2
** edges.
*/
#define IO_INTERRUPTS
#include "io.h"
#include "uart.h"

#define PIN      2
#define FORCED   3
#define BUTTON   10

volatile UINT32 Results[4];
volatile UINT32 GpioWait = 3000;        /* ms to wait for the button */
static volatile UINT32 Taken, Buttons, Seen, Other;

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

/* IoInterrupt: Each bank's events: counted, a level and a forced one disabled, since
** nothing else ends them, the edges acknowledged. */
void IoInterrupt(UINT32 line)
{
  int n;
  if (line != IRQ_IO_BANK0) {
     Other += 1;
     for (;;);
  }
  for (n = 0; n < 4; n++) {
     UINT32 events = REG(IO_INTS(n));
     if (events == 0)
        continue;
     if (n == BUTTON / 8 && (events & (EDGE_LOW(BUTTON) | EDGE_HIGH(BUTTON))))
        Buttons += 1;
     if (n == 0)
        Seen |= events;
     REG(IO_INTE(n) + ALIAS_CLR) = events & 0x33333333u;
     REG(IO_INTF(n) + ALIAS_CLR) = events;
     REG(IO_INTR(n)) = events;
  }
  Taken += 1;
}

static UINT32 failed;

static void Expect(int ok, int bit)
{
  if (!ok)
     failed |= 1u << bit;
}

/* Settle: The time for a pin's level to cross SIO's two registers and for its
** interrupt, if any, to be taken: a few cycles; 20 us is plenty. */
static void Settle(void)
{
  IoWait(20);
}

int main(void)
{
  UINT32 before, start;
  int i;
  IoStart();
  IoEnable(IRQ_IO_BANK0);

  /* The pin driven low; its function set and read back. */
  REG(GPIO_OUT_CLR) = 1u << PIN;
  REG(GPIO_OE_SET) = 1u << PIN;
  Expect(REG(IO_CTRL(PIN)) == FUNCSEL_NULL, 0);
  REG(IO_CTRL(PIN)) = FUNCSEL_SIO;
  Expect(REG(IO_CTRL(PIN)) == FUNCSEL_SIO, 1);
  Settle();
  REG(IO_INTR(0)) = 0xffffffffu;
  Expect((REG(IO_INTR(0)) >> 4 * PIN & 15) == 1, 2);            /* LEVEL_LOW alone */

  /* A rising edge, enabled: one interrupt, and what the handler saw. */
  REG(IO_INTE(0) + ALIAS_SET) = EDGE_HIGH(PIN);
  REG(GPIO_OUT_SET) = 1u << PIN;
  Settle();
  Expect(Taken == 1, 3);
  Expect(Seen == EDGE_HIGH(PIN), 4);
  Expect((REG(IO_STATUS(PIN)) & (1u << 17 | 1u << 9)) == (1u << 17 | 1u << 9), 5);

  /* A falling edge, not enabled: kept in INTR, no interrupt. */
  REG(GPIO_OUT_CLR) = 1u << PIN;
  Settle();
  Expect(Taken == 1, 6);
  Expect((REG(IO_INTR(0)) >> 4 * PIN & 15) == 5, 7);            /* LEVEL_LOW, EDGE_LOW */
  REG(IO_INTR(0)) = EDGE_LOW(PIN);
  Expect((REG(IO_INTR(0)) >> 4 * PIN & 15) == 1, 8);

  /* Both edges, ten of them: an interrupt each. */
  REG(IO_INTE(0) + ALIAS_SET) = EDGE_LOW(PIN);
  before = Taken;
  for (i = 0; i < 10; i++) {
     REG(i & 1 ? GPIO_OUT_CLR : GPIO_OUT_SET) = 1u << PIN;
     Settle();
  }
  Expect(Taken - before == 10, 9);
  REG(IO_INTE(0)) = 0;

  /* A level: it interrupts until the handler disables it, once. */
  REG(GPIO_OUT_SET) = 1u << PIN;
  Settle();
  REG(IO_INTR(0)) = 0xffffffffu;
  before = Taken;
  Seen = 0;
  REG(IO_INTE(0)) = LEVEL_HIGH(PIN);
  Settle();
  Expect(Taken - before == 1, 10);
  Expect(Seen == LEVEL_HIGH(PIN), 11);
  Expect(REG(IO_INTE(0)) == 0, 12);
  REG(GPIO_OUT_CLR) = 1u << PIN;
  Settle();
  REG(IO_INTR(0)) = 0xffffffffu;

  /* An event forced on another pin, which never moves. */
  before = Taken;
  Seen = 0;
  REG(IO_INTE(0)) = EDGE_LOW(FORCED);
  REG(IO_INTF(0)) = EDGE_LOW(FORCED);
  Settle();
  Expect(Taken - before == 1, 13);
  Expect(Seen == EDGE_LOW(FORCED), 14);
  Expect(REG(IO_INTF(0)) == 0, 15);
  REG(IO_INTE(0)) = 0;

  /* The button: its edges counted while the image waits. */
  REG(IO_INTR(BUTTON / 8)) = 0xffffffffu;
  REG(IO_INTE(BUTTON / 8)) = EDGE_LOW(BUTTON) | EDGE_HIGH(BUTTON);
  for (i = 0; i < (int)GpioWait; i++) {
     start = IoCycles();
     while (IoCycles() - start < SOC_KHZ);
  }
  REG(IO_INTE(BUTTON / 8)) = 0;
  Expect(Other == 0 && IoFaults == 0, 16);

  Results[1] = Taken;
  Results[2] = failed;
  Results[3] = Buttons;
  Text(failed ? "gpio FAILED, " : "gpio ok, ");
  Number(Taken);
  Text(" interrupts, ");
  Number(Buttons);
  Text(" of the button\r\n");
  while ((UART_FR & (UART_FR_TXFE | UART_FR_BUSY)) != UART_FR_TXFE);   /* the line sent */
  Results[0] = 0x4750494Fu;
  for (;;);
}
