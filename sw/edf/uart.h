/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The UART of the board's SoC (fpga/soc_uart.v), polled. Only the SoC has it: the
** bench of sim/rp2350 does not.
*/
#ifndef UART_H
#define UART_H

#include "Escapement.h"

#define UART_BASE   0x40070000u
#define UART_DATA   (*(volatile UINT32 *)(UART_BASE + 0x0))
#define UART_STATUS (*(volatile UINT32 *)(UART_BASE + 0x4))
#define UART_DIV    (*(volatile UINT32 *)(UART_BASE + 0x8))

#define UART_TX_FULL  1u
#define UART_RX_EMPTY 2u
#define UART_TX_IDLE  4u
#define UART_RX_LOST  8u

/* UartPut: Sends a byte, waiting while the transmitter is full. */
static inline void UartPut(char c)
{
  while (UART_STATUS & UART_TX_FULL)
     ;
  UART_DATA = (UINT8)c;
}

/* UartGet: The oldest byte received, or -1 if none. */
static inline INT32 UartGet(void)
{
  UINT32 d = UART_DATA;
  return d & 0x100 ? -1 : (INT32)(d & 0xff);
}

#endif
