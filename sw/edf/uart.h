/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** UART0 of the board's SoC (fpga/soc_uart.v), a PL011 as on the RP2350, polled. It
** leaves reset set up, 115,200 baud at the SoC's clock (fpga/clock.mk). Only the SoC has it: the bench of
** sim/rp2350 does not. Included after an Escapement.h, this kernel's or Escapement's
** (sw/forth), for its types.
*/
#ifndef UART_H
#define UART_H

#define UART_BASE   0x40070000u
#define UART_DR     (*(volatile UINT32 *)(UART_BASE + 0x00))
#define UART_RSR    (*(volatile UINT32 *)(UART_BASE + 0x04))
#define UART_FR     (*(volatile UINT32 *)(UART_BASE + 0x18))
#define UART_SIZE   0x48u                     /* the registers, up to ICR */

#define UART_FR_BUSY  (1u << 3)
#define UART_FR_RXFE  (1u << 4)
#define UART_FR_TXFF  (1u << 5)
#define UART_FR_TXFE  (1u << 7)
#define UART_RSR_OE   (1u << 3)               /* a byte lost, the receiver full */

/* UartPut: Sends a byte, waiting while the transmitter is full. */
static inline void UartPut(char c)
{
  while (UART_FR & UART_FR_TXFF)
     ;
  UART_DR = (UINT8)c;
}

/* UartGet: The oldest byte received, or -1 if none. */
static inline INT32 UartGet(void)
{
  if (UART_FR & UART_FR_RXFE)
     return -1;
  return (INT32)(UART_DR & 0xff);
}

#endif
