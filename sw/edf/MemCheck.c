/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The SoC's SPI flash and SDRAM, checked from C, a line each:
** - the flash's JEDEC ID and status through QMI's direct mode, as software that erases
**   and programs a Pico 2's flash drives it; 64 words read through the XIP against the
**   same read through direct mode, at 0 (the bitstream) and at 0x400000 (the boot image);
**   with FlashWrite set, the sector at 0xfd0000, below the Forth's store, unused, erased,
**   programmed with a page and read back through the XIP, then erased again;
** - the SDRAM: every Stride-th word of its 32 MiB written with its own address, then
**   read back, then bytes and halfwords written into words and read back whole; the
**   cycles of a read and of a write, as a core sees them in a loop.
** Then "done". The results are kept in words too, for tools/fpga_run.py to read on the
** board, where the console is the debugger's while it loads the image: FlashId,
** FlashStatus, SdramWords, ReadCycles, WriteCycles, Errors, and Done, 1 at the end.
** For the SoC only (make -C sw/edf fpga):
** fpga/build-sim/soc_sim build-fpga/MemCheck.elf --cycles 40000000
** Stride is 4099 words, 2,047 of them; 1, every word, takes some 100 million cycles,
** 6 s on the board: MemAll.elf is built so, -DSTRIDE=1, as --set cannot reach the board.
*/
#include "Escapement.h"
#include "uart.h"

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
#define SDRAM       0x11000000u
#define SDRAM_WORDS (32u << 18)
#define SCRATCH     0xfd0000u     /* below the Forth's store, the last 128 KiB */

#ifndef STRIDE
#define STRIDE 4099
#endif
volatile UINT32 Stride = STRIDE;
volatile UINT32 FlashWrite = 1;
volatile UINT32 Errors;
volatile UINT32 Fails[4][3];   /* the first failures: address, got, wanted */
volatile UINT32 FlashId, FlashStatus, SdramWords, ReadCycles, WriteCycles, Done;

static void Text(const char *s) { while (*s) UartPut(*s++); }

static void Hex(UINT32 v, int digits)
{
  while (digits--)
     UartPut("0123456789abcdef"[v >> (4 * digits) & 15]);
}

static void Dec(UINT32 v)
{
  char b[11];
  int n = 0;
  do b[n++] = (char)('0' + v % 10); while (v /= 10);
  while (n--)
     UartPut(b[n]);
}

static UINT32 Cycles(void)
{
  UINT32 c;
  __asm volatile ("csrr %0, mcycle" : "=r"(c));
  return c;
}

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
  while (Status() & 1)
     ;
}

static void Erase(UINT32 a)
{
  UINT8 c[4] = {0x20, (UINT8)(a >> 16), (UINT8)(a >> 8), (UINT8)a};
  Command(0x06);
  Transfer(c, 4, 4);
  Wait();
}

/* Read: the word at a through direct mode, as the XIP reads it. */
static UINT32 Read(UINT32 a)
{
  UINT8 c[8] = {0x03, (UINT8)(a >> 16), (UINT8)(a >> 8), (UINT8)a, 0, 0, 0, 0};
  return Transfer(c, 8, 4);
}

static void Fail(const char *what, UINT32 a, UINT32 got, UINT32 want)
{
  if (Errors < 4) {
     Fails[Errors][0] = a;
     Fails[Errors][1] = got;
     Fails[Errors][2] = want;
  }
  if (Errors++ < 4) {
     Text(" ");
     Text(what);
     Text(" at ");
     Hex(a, 8);
     Text(": ");
     Hex(got, 8);
     Text(", want ");
     Hex(want, 8);
  }
}

static void Flash(void)
{
  UINT8 id[4] = {0x9f, 0, 0, 0};
  UINT32 i, a, v;
  Text("flash id ");
  v = Transfer(id, 4, 1);
  FlashId = (v & 0xff) << 16 | (v & 0xff00) | (v >> 16 & 0xff);
  Hex(FlashId, 6);
  Text(" status ");
  FlashStatus = Status();
  Hex(FlashStatus, 2);
  REG(DIRECT_CSR) = 0;
  for (a = 0; a <= 0x400000; a += 0x400000)
     for (i = 0; i < 64; i++) {
        v = REG(XIP + a + 4 * i);
        REG(DIRECT_CSR) = CSR_EN;
        if (Read(a + 4 * i) != v)
           Fail("xip", a + 4 * i, v, Read(a + 4 * i));
        REG(DIRECT_CSR) = 0;
     }
  Text(Errors ? "" : ", xip ok");
  if (FlashWrite) {
     UINT8 page[4 + 256];
     REG(DIRECT_CSR) = CSR_EN;
     Erase(SCRATCH);
     page[0] = 0x02;
     page[1] = (UINT8)(SCRATCH >> 16);
     page[2] = (UINT8)(SCRATCH >> 8);
     page[3] = (UINT8)SCRATCH;
     for (i = 0; i < 256; i++)
        page[4 + i] = (UINT8)(i * 7 + 3);
     Command(0x06);
     Transfer(page, 4 + 256, 4 + 256);
     Wait();
     REG(DIRECT_CSR) = 0;
     for (i = 0; i < 64; i++) {
        UINT32 want = (UINT32)page[4 + 4 * i] | (UINT32)page[5 + 4 * i] << 8 |
                      (UINT32)page[6 + 4 * i] << 16 | (UINT32)page[7 + 4 * i] << 24;
        v = REG(XIP + SCRATCH + 4 * i);
        if (v != want)
           Fail("program", SCRATCH + 4 * i, v, want);
     }
     REG(DIRECT_CSR) = CSR_EN;
     Erase(SCRATCH);
     REG(DIRECT_CSR) = 0;
     v = REG(XIP + SCRATCH);
     if (v != 0xffffffffu)
        Fail("erase", SCRATCH, v, 0xffffffffu);
     Text(Errors ? "" : ", program and erase ok");
  }
  Text("\r\n");
}

static void Sdram(void)
{
  volatile UINT32 *m = (volatile UINT32 *)SDRAM;
  UINT32 i, n = 0, before = Errors, t, sink = 0;
  for (i = 0; i < SDRAM_WORDS; i += Stride)
     m[i] = SDRAM + 4 * i;
  for (i = 0; i < SDRAM_WORDS; i += Stride, n++)
     if (m[i] != SDRAM + 4 * i)
        Fail("sdram", SDRAM + 4 * i, m[i], SDRAM + 4 * i);
  for (i = 0; i < 64; i++) {
     volatile UINT8 *b = (volatile UINT8 *)&m[i * 4099 % SDRAM_WORDS];
     volatile UINT16 *h = (volatile UINT16 *)b;
     m[i * 4099 % SDRAM_WORDS] = 0x11223344u;
     b[i & 3] = 0xa5;
     if (i & 1)
        h[1] = 0x6789;
     UINT32 want = (0x11223344u & ~(0xffu << 8 * (i & 3))) | 0xa5u << 8 * (i & 3);
     if (i & 1)
        want = (want & 0xffff) | 0x67890000u;
     if (m[i * 4099 % SDRAM_WORDS] != want)
        Fail("bytes", (UINT32)(uintptr_t)b, m[i * 4099 % SDRAM_WORDS], want);
  }
  SdramWords = n;
  Text("sdram ");
  Dec(n);
  Text(" words");
  Text(Errors == before ? " ok" : "");
  t = Cycles();
  for (i = 0; i < 1024; i++)
     sink += m[i * 64];
  t = Cycles() - t;
  ReadCycles = t;
  Text(", 1024 reads ");
  Dec(t);
  t = Cycles();
  for (i = 0; i < 1024; i++)
     m[i * 64] = sink;
  t = Cycles() - t;
  WriteCycles = t;
  Text(" cycles, 1024 writes ");
  Dec(t);
  Text("\r\n");
}

int main(void)
{
  __asm volatile ("csrw mcountinhibit, zero");   /* Hazard3 starts with it counting not */
  Flash();
  Sdram();
  Text(Errors ? "FAIL\r\n" : "done\r\n");
  Done = 1;
  for (;;);
}
