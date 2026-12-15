/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The PMP's refusals, in machine mode, as Escapement's stack guard uses them
** (Escapement_RISCV.c): region 0, NAPOT over a 1 KB block, no access, bound by
** PMPCFGM0 without the lock. A load and a store inside the block must trap with causes 5
** and 7, the load's register keep its value and the store leave the memory unchanged;
** a load and a store on each side of the block must go through. Each refused access is
** tried alone, after a store to a peripheral and after a store to the SRAM, so that it
** comes while the bus is still busy with the access before. The trap handler skips the
** instruction, which is 32 bits wide.
**
** Results: the marker 0x504D5043, the faults counted, then a bit a failed check, 0
** when all pass. fpga/build-sim/soc_sim build-fpga/PmpCheck.elf --dump Results 3.
*/
#include "Escapement.h"

volatile UINT32 Results[3];
/* The guarded block, Area's second kilobyte, with a kilobyte on each side. */
static volatile UINT32 Area[768] __attribute__((aligned(1024)));
#define Guard (&Area[256])
static volatile UINT32 Outside[2];
volatile UINT32 Causes[16];
volatile UINT32 Faults;

void PmpTrap(void);
__asm__(
"    .option push\n"
"    .option norvc\n"
"    .align 4\n"
"    .global PmpTrap\n"
"PmpTrap:\n"
"    addi sp, sp, -16\n"
"    sw t0, 0(sp)\n"
"    sw t1, 4(sp)\n"
"    la t0, Faults\n"
"    lw t1, 0(t0)\n"
"    addi t1, t1, 1\n"
"    sw t1, 0(t0)\n"
"    andi t1, t1, 15\n"
"    slli t1, t1, 2\n"
"    la t0, Causes\n"
"    add t0, t0, t1\n"
"    csrr t1, mcause\n"
"    sw t1, 0(t0)\n"
"    csrr t1, mepc\n"
"    addi t1, t1, 4\n"
"    csrw mepc, t1\n"
"    lw t0, 0(sp)\n"
"    lw t1, 4(sp)\n"
"    addi sp, sp, 16\n"
"    mret\n"
"    .option pop\n");

/* A load and a store, 32 bits wide, so that the handler skips them by 4. */
static inline UINT32 Load(volatile UINT32 *p, UINT32 keep)
{
  __asm volatile (".option push\n .option norvc\n lw %0, 0(%1)\n .option pop"
                  : "+r"(keep) : "r"(p) : "memory");
  return keep;
}

static inline void Store(volatile UINT32 *p, UINT32 v)
{
  __asm volatile (".option push\n .option norvc\n sw %1, 0(%0)\n .option pop"
                  :: "r"(p), "r"(v) : "memory");
}

/* A store to the bus just before: a peripheral (the watchdog's SCRATCH1), the SRAM. */
#define PERIPHERAL ((volatile UINT32 *)0x400D8010u)
static volatile UINT32 Scratch;

static UINT32 failed;

static void Expect(int ok, int bit)
{
  if (!ok)
     failed |= 1u << bit;
}

int main(void)
{
  UINT32 v, before, pass;
  int i;
  for (i = 0; i < 256; i++)
     Guard[i] = 0xA5000000u + i;
  __asm volatile ("csrw mtvec, %0" :: "r"((UINT32)PmpTrap));
  __asm volatile ("csrw pmpaddr0, %0" :: "r"(((UINT32)Guard | (1024u / 2 - 1)) >> 2));
  __asm volatile ("csrc pmpcfg0, %0" :: "r"(0xFFu));
  __asm volatile ("csrs pmpcfg0, %0" :: "r"(0x18u));          /* A = NAPOT, no RWX */
  __asm volatile ("csrs 0xbd0, %0" :: "r"(1u));                /* PMPCFGM0 */

  for (pass = 0; pass < 3; pass++) {
     before = Faults;
     if (pass == 1) {
        *PERIPHERAL = 0;
     } else if (pass == 2) {
        Scratch = pass;
     }
     v = Load(&Guard[0], 0x1234u);
     Expect(v == 0x1234u, 0);
     Expect(Faults == before + 1 && Causes[(before + 1) & 15] == 5, 1);
     if (pass == 1)
        *PERIPHERAL = 0;
     else if (pass == 2)
        Scratch = pass;
     Store(&Guard[255], 0xDEADBEEFu);
     Expect(Faults == before + 2 && Causes[(before + 2) & 15] == 7, 2);
  }
  /* Next to the block, on each side: no fault. */
  before = Faults;
  Outside[0] = Load(&Area[255], 0);
  Store(&Area[512], 0x5A5A5A5Au);
  Outside[1] = Load(&Area[512], 0);
  Expect(Faults == before && Outside[1] == 0x5A5A5A5Au, 3);

  /* The guard off again: the block as written before the checks. */
  __asm volatile ("csrc 0xbd0, %0" :: "r"(1u));
  __asm volatile ("csrc pmpcfg0, %0" :: "r"(0xFFu));
  for (i = 0; i < 256; i++)
     if (Guard[i] != 0xA5000000u + i)
        Expect(0, 4);

  Results[1] = Faults;
  Results[2] = failed;
  Results[0] = 0x504D5043u;
  for (;;);
}
