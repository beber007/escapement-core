/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The watchdog of the board's SoC (fpga/soc_watchdog.v): the RP2350's, at its address,
** and its microsecond from the TICKS block, as SoakPico2.c of Escapement arms it. Only
** the SoC has it: the bench of sim/rp2350 keeps what is written there and does nothing.
*/
#ifndef WATCHDOG_H
#define WATCHDOG_H

#include "Escapement.h"

#define WATCHDOG_BASE     0x400D8000u
#define WATCHDOG_CTRL     (*(volatile UINT32 *)(WATCHDOG_BASE + 0x00))
#define WATCHDOG_LOAD     (*(volatile UINT32 *)(WATCHDOG_BASE + 0x04))
#define WATCHDOG_REASON   (*(volatile UINT32 *)(WATCHDOG_BASE + 0x08))
#define WATCHDOG_SCRATCH  ((volatile UINT32 *)(WATCHDOG_BASE + 0x0C))

#define WATCHDOG_TRIGGER  (1u << 31)
#define WATCHDOG_ENABLE   (1u << 30)
#define WATCHDOG_TIME     0x00FFFFFFu
#define WATCHDOG_FORCE    2u   /* REASON */
#define WATCHDOG_TIMER    1u

#define TICKS_WATCHDOG_CTRL   (*(volatile UINT32 *)(0x40108000u + 0x30))
#define TICKS_WATCHDOG_CYCLES (*(volatile UINT32 *)(0x40108000u + 0x34))

#endif
