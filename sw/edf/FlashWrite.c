/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** Writes a boot image of tools/mkflash.py into the board's flash at 0x400000, where the
** ROM looks for one (fpga/rom.S), through QMI's direct mode, then reads it back through
** the XIP. The image is built in: make -C sw/edf fpga FLASH_IMAGE=file,
** then tools/fpga_run.py build-fpga/FlashWrite.elf --symbol Written --symbol Errors
** --symbol Done. Only the sectors the image needs are erased, 4 KiB each; nothing below
** 0x400000 is touched, where the board keeps its bitstreams. The first page, with the
** header, is programmed last: a reset meanwhile leaves no magic, and the ROM starts the
** SRAM rather than stopping on a wrong sum. A flash that stays busy for some seconds
** counts as an error and is given up.
*/
#include "Escapement.h"

#define REG(a)      (*(volatile UINT32 *)(a))
#define QMI         0x400d0000u
#define DIRECT_CSR  (QMI + 0x0)
#define DIRECT_TX   (QMI + 0x4)
#define DIRECT_RX   (QMI + 0x8)
#define CSR_EN      0x1u
#define CSR_BUSY    0x2u
#define CSR_CS      0x4u
#define CSR_RXEMPTY 0x10000u
#define CSR_TXFULL  0x400u
#define TX_NOPUSH   0x100000u
#define XIP         0x10000000u

#define BOOT        0x400000u

extern const UINT8 Image[], ImageEnd[];
__asm(".section .rodata\n.balign 4\n.global Image\nImage:\n.incbin \"" FLASH_IMAGE "\"\n"
      ".global ImageEnd\nImageEnd:\n.previous");

volatile UINT32 Written, Errors, Done;

/* Transfer: n bytes out, CS asserted around them; the first `command` push nothing into
** DIRECT_RX, the others (4 at most, as many as it holds) come back, the first lowest. */
static UINT32 Transfer(const UINT8 *out, int n, int command)
{
  UINT32 in = 0;
  int i;
  REG(DIRECT_CSR) = CSR_EN | CSR_CS;
  for (i = 0; i < n; i++) {
     while (REG(DIRECT_CSR) & CSR_TXFULL)
        ;
     REG(DIRECT_TX) = out[i] | (i < command ? TX_NOPUSH : 0);
  }
  while (REG(DIRECT_CSR) & CSR_BUSY)
     ;
  for (i = 0; i < n - command; i++)
     in |= (REG(DIRECT_RX) & 0xff) << 8 * i;
  REG(DIRECT_CSR) = CSR_EN;
  return in;
}

static UINT8 Status(void)
{
  UINT8 c[2] = {0x05, 0};
  return (UINT8)Transfer(c, 2, 1);
}

static void Command(UINT8 c)
{
  Transfer(&c, 1, 1);
}

static void Wait(void)
{
  UINT32 n = 0;
  while (Status() & 1)
     if (++n == 1000000u) {
        Errors++;
        return;
     }
}

static void Erase(UINT32 a)
{
  UINT8 c[4] = {0x20, (UINT8)(a >> 16), (UINT8)(a >> 8), (UINT8)a};
  Command(0x06);
  Transfer(c, 4, 4);
  Wait();
}

/* Program: The page at a of the image, n bytes, the write enabled first. */
static void Program(UINT32 a, UINT32 n)
{
  UINT32 k = n - a < 256 ? n - a : 256, i;
  UINT8 page[4 + 256];
  page[0] = 0x02;
  page[1] = (UINT8)((BOOT + a) >> 16);
  page[2] = (UINT8)((BOOT + a) >> 8);
  page[3] = (UINT8)(BOOT + a);
  for (i = 0; i < k; i++)
     page[4 + i] = Image[a + i];
  Command(0x06);
  Transfer(page, (int)(4 + k), (int)(4 + k));
  Wait();
  Written += k;
}

int main(void)
{
  UINT32 n = (UINT32)(ImageEnd - Image), a;
  REG(DIRECT_CSR) = CSR_EN;
  for (a = 0; a < n; a += 0x1000)
     Erase(BOOT + a);
  for (a = 256; a < n; a += 256)
     Program(a, n);
  Program(0, n);
  REG(DIRECT_CSR) = 0;
  for (a = 0; a < n; a++)
     if (*(volatile UINT8 *)(XIP + BOOT + a) != Image[a])
        Errors++;
  Done = 1;
  for (;;);
}
