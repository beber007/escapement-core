/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The pins of the board's SoC, at the RP2350's addresses: IO_BANK0 and its interrupts
** (fpga/soc_io.v), the PWM (fpga/soc_pwm.v) and SPI0 (fpga/soc_spi.v), with what an
** image without the kernel needs to take their interrupts: GpioCheck.c, PwmCheck.c and
** SpiCheck.c. Only the SoC has them: the bench of sim/rp2350 does not.
*/
#ifndef IO_H
#define IO_H

#include "Escapement.h"

#ifndef SOC_KHZ
#define SOC_KHZ       18750u      /* the SoC's clock, fpga/clock.mk */
#endif

#define REG(a)        (*(volatile UINT32 *)(a))
#define ALIAS_XOR     0x1000u     /* the RP2350's atomic aliases of a register */
#define ALIAS_SET     0x2000u
#define ALIAS_CLR     0x3000u

#define RESETS        0x40020000u
#define RESETS_DONE   (RESETS + 0x08)
#define RESET_PWM     (1u << 16)
#define RESET_SPI0    (1u << 18)

#define IO_BANK0      0x40028000u
#define IO_STATUS(p)  (IO_BANK0 + 8 * (p))
#define IO_CTRL(p)    (IO_BANK0 + 8 * (p) + 4)
#define IO_INTR(n)    (IO_BANK0 + 0x230 + 4 * (n))      /* pins 8n to 8n + 7 */
#define IO_INTE(n)    (IO_BANK0 + 0x248 + 4 * (n))
#define IO_INTF(n)    (IO_BANK0 + 0x260 + 4 * (n))
#define IO_INTS(n)    (IO_BANK0 + 0x278 + 4 * (n))
#define FUNCSEL_PWM   4u
#define FUNCSEL_SIO   5u
#define FUNCSEL_NULL  31u
/* A pin's four events, in its bank's registers. */
#define LEVEL_LOW(p)  (1u << (4 * ((p) % 8)))
#define LEVEL_HIGH(p) (2u << (4 * ((p) % 8)))
#define EDGE_LOW(p)   (4u << (4 * ((p) % 8)))
#define EDGE_HIGH(p)  (8u << (4 * ((p) % 8)))

#define SIO           0xd0000000u
#define GPIO_IN       (SIO + 0x04)
#define GPIO_OUT_SET  (SIO + 0x18)
#define GPIO_OUT_CLR  (SIO + 0x20)
#define GPIO_OE_SET   (SIO + 0x38)
#define GPIO_OE_CLR   (SIO + 0x40)

#define PWM           0x400a8000u
#define PWM_CSR(s)    (PWM + 0x14 * (s) + 0x00)
#define PWM_DIV(s)    (PWM + 0x14 * (s) + 0x04)
#define PWM_CTR(s)    (PWM + 0x14 * (s) + 0x08)
#define PWM_CC(s)     (PWM + 0x14 * (s) + 0x0c)
#define PWM_TOP(s)    (PWM + 0x14 * (s) + 0x10)
#define PWM_EN        (PWM + 0xf0)
#define PWM_INTR      (PWM + 0xf4)
#define PWM_INTE      (PWM + 0xf8)
#define PWM_INTF      (PWM + 0xfc)
#define PWM_INTS      (PWM + 0x100)

#define SPI0          0x40080000u
#define SPI_CR0       (SPI0 + 0x00)
#define SPI_CR1       (SPI0 + 0x04)
#define SPI_DR        (SPI0 + 0x08)
#define SPI_SR        (SPI0 + 0x0c)
#define SPI_CPSR      (SPI0 + 0x10)
#define SPI_RIS       (SPI0 + 0x18)
#define SPI_ICR       (SPI0 + 0x20)
#define SPI_SR_TNF    2u
#define SPI_SR_RNE    4u
#define SPI_SR_BSY    16u

#define IRQ_PWM_WRAP  8           /* PWM_IRQ_WRAP_0 */
#define IRQ_IO_BANK0  21          /* IO_IRQ_BANK0 */

static inline UINT32 IoCycles(void)
{
  UINT32 c;
  __asm volatile ("csrr %0, mcycle" : "=r"(c));
  return c;
}

/* IoWait: Holds the processor for a time in microseconds. */
static inline void IoWait(UINT32 us)
{
  UINT32 start = IoCycles();
  while (IoCycles() - start < us * (SOC_KHZ / 10) / 100);
}

#ifdef IO_INTERRUPTS
/* The external interrupts of an image without the kernel, for one that defines
** IO_INTERRUPTS before this file. IoTrap is the trap's entry, for mtvec; it calls
** IoInterrupt, the image's, with each line that is pending and enabled, until none is,
** so IoInterrupt must silence its line's source. Any other trap counts in IoFaults and
** stops there. */
void IoInterrupt(UINT32 line);
volatile UINT32 IoFaults;

__attribute__((interrupt("machine"), aligned(4))) void IoTrap(void)
{
  UINT32 cause, next;
  __asm volatile ("csrr %0, mcause" : "=r"(cause));
  if (cause != 0x8000000bu) {
     IoFaults += 1;
     for (;;);
  }
  for (;;) {
     __asm volatile ("csrr %0, 0xbe4" : "=r"(next));    /* meinext */
     if (next >> 31)
        break;
     IoInterrupt(next >> 2);
  }
}

/* IoStart: mcycle counting, the trap's entry set, external interrupts on. */
static inline void IoStart(void)
{
  __asm volatile ("csrw mcountinhibit, zero");
  __asm volatile ("csrw mtvec, %0" :: "r"((UINT32)IoTrap));
  __asm volatile ("csrs mie, %0" :: "r"(1u << 11));
  __asm volatile ("csrsi mstatus, 8");
}

/* IoEnable: The line enabled in the core's controller, meiea: sixteen lines a window,
** the window's number in the low bits of what is written. */
static inline void IoEnable(UINT32 line)
{
  __asm volatile ("csrs 0xbe0, %0" :: "r"((1u << 16 << line % 16) | line / 16));
}
#endif

#endif
