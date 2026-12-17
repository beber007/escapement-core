/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The SDRAM and its cache under both cores at once (fpga/soc_sdram.v, behind the memory
** bus's arbiter): core 0 launches core 1 through the ROM's sequence, as the RP2350's
** bootrom takes it, then each core, over and over until Duration milliseconds have
** passed:
** - writes Words words of its own region, 256 KiB apart from the other's, so that the
**   two evict each other's lines, each word its address, the pass and the core, some of
**   them a byte or a halfword at a time; then reads them all back;
** - writes its own words of a shared region, the even ones core 0's, the odd ones core
**   1's, so that both write the same lines, and reads the other core's: each must name
**   its own index and that core, and its pass never go back.
** Results: the marker 0x4d445541, written last, then for each core its passes, its
** errors, and the other core's words it read.
**
**   fpga/build-sim/soc_sim build-fpga/MemDual.elf --cycles 6000000 --set Duration 40 \
**       --set Words 1024 --dump Results 7
**
** For the SoC only (make -C sw/edf fpga). On the board, tools/fpga_run.py --seconds 12.
*/
#include "Escapement.h"

#define REG(a)        (*(volatile UINT32 *)(a))
#define SIO           0xd0000000u
#define FIFO_ST       (SIO + 0x050)
#define FIFO_WR       (SIO + 0x054)
#define FIFO_RD       (SIO + 0x058)
#define PSM_FRCE_OFF  0x40018004u
#define ALIAS_CLR     0x3000u
#define OWN(c)        (0x11100000u + 0x40000u * (c))
#define SHARED        0x11200000u
#define SHARED_WORDS  1024
#ifndef SOC_KHZ
#define SOC_KHZ       18750u
#endif

volatile UINT32 Results[7];
volatile UINT32 Duration = 10000;   /* ms */
volatile UINT32 Words = 16384;      /* of each core's region, 64 KiB */
static volatile UINT32 Passes[2], Errors[2], Crossed[2], Stop, Stopped;
static UINT32 Seen[2][SHARED_WORDS / 2];
static UINT32 Stack1[256];

static inline UINT32 Cycles(void)
{
  UINT32 c;
  __asm volatile ("csrr %0, mcycle" : "=r"(c));
  return c;
}

static inline void Unblock(void)
{
  __asm volatile ("slt x0, x0, x1");   /* h3.unblock */
}

static UINT32 Value(UINT32 core, UINT32 pass, UINT32 i)
{
  return core << 31 | (pass & 0x7fffu) << 16 | (i & 0xffffu);
}

/* Pass: Each core's work, once. */
static void Pass(UINT32 core)
{
  volatile UINT32 *own = (volatile UINT32 *)OWN(core);
  volatile UINT32 *shared = (volatile UINT32 *)SHARED;
  UINT32 pass = Passes[core], n = Words, i, v, other = core ^ 1;
  for (i = 0; i < n; i++) {
     v = Value(core, pass, i) ^ i * 0x9e3779b9u;
     if (i % 7 == 3) {
        volatile UINT8 *b = (volatile UINT8 *)&own[i];
        b[0] = (UINT8)v, b[1] = (UINT8)(v >> 8), b[2] = (UINT8)(v >> 16), b[3] = (UINT8)(v >> 24);
     } else if (i % 7 == 5) {
        volatile UINT16 *h = (volatile UINT16 *)&own[i];
        h[1] = (UINT16)(v >> 16), h[0] = (UINT16)v;
     } else
        own[i] = v;
  }
  for (i = 0; i < n; i++)
     if (own[i] != (Value(core, pass, i) ^ i * 0x9e3779b9u))
        Errors[core] += 1;
  for (i = core; i < SHARED_WORDS; i += 2)
     shared[i] = Value(core, pass, i);
  for (i = other; i < SHARED_WORDS; i += 2) {
     v = shared[i];
     if (v == 0)
        continue;   /* not written yet */
     if (v >> 31 != other || (v & 0xffffu) != i || (v >> 16 & 0x7fffu) < Seen[core][i / 2])
        Errors[core] += 1;
     Seen[core][i / 2] = v >> 16 & 0x7fffu;
     Crossed[core] += 1;
  }
  Passes[core] = pass + 1;
}

static void Core1(void)
{
  while (!Stop)
     Pass(1);
  Stopped = 1;
  for (;;)
     ;
}

__attribute__((naked, aligned(64))) static void Vectors1(void)
{
  __asm volatile ("j Vectors1");
}

/* Launch: The RP2350's sequence through the FIFOs, 0, 0, 1, the vector table, the
** stack and the entry, each echoed; a wrong echo starts it again. */
static void Launch(void)
{
  UINT32 seq[6] = {0, 0, 1, (UINT32)Vectors1, (UINT32)&Stack1[256], (UINT32)Core1};
  int i = 0;
  REG(PSM_FRCE_OFF + ALIAS_CLR) = 1u << 24;
  while (i < 6) {
     UINT32 c = seq[i], r;
     if (c == 0) {
        while (REG(FIFO_ST) & 1)
           (void)REG(FIFO_RD);
        Unblock();
     }
     while (!(REG(FIFO_ST) & 2))
        ;
     REG(FIFO_WR) = c;
     Unblock();
     while (!(REG(FIFO_ST) & 1))
        ;
     r = REG(FIFO_RD);
     i = r == c ? i + 1 : 0;
  }
}

int main(void)
{
  UINT32 start, i;
  __asm volatile ("csrw mcountinhibit, zero");
  for (i = 0; i < SHARED_WORDS; i++)
     ((volatile UINT32 *)SHARED)[i] = 0;
  Launch();
  start = Cycles();
  while (Cycles() - start < Duration * SOC_KHZ)
     Pass(0);
  Stop = 1;
  while (!Stopped)
     ;
  for (i = 0; i < 2; i++)
     Results[1 + 3 * i] = Passes[i], Results[2 + 3 * i] = Errors[i], Results[3 + 3 * i] = Crossed[i];
  Results[0] = 0x4d445541u;
  for (;;)
     ;
}
