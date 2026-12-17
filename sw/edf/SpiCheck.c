/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** SPI0 of the SoC (fpga/soc_spi.v), the RP2350's PL022, polled: taken out of reset,
** then eight frames sent with the output looped to the input inside (LBM), which must
** come back, so that the check needs nothing on the lines. Then what is on the lines:
** four bytes in mode 3, $9F first, the select held over them, and a frame of 16 bits
** in mode 0, $9F00. A flash of the 25 series answers its identification, as the one of
** the simulation does ($EF $40 $18); a jumper from the data out to the data in, gp[6]
** to gn[6] on the ULX3S, or --spi-loop, sends the frames back; nothing wired reads
** ones. With the jumper, two frames at the fastest rate, a bit every two cycles, must
** come back too.
**
** Results: the marker 0x53504930, written last, 8 frames, a bit a failed check, 0 when
** all pass, the four bytes of mode 3, the frame of mode 0, and 1 for a flash, 2 for the
** jumper, 0 for nothing. It prints a line too. For the SoC only (make -C sw/edf fpga):
**
**   fpga/build-sim/soc_sim build-fpga/SpiCheck.elf --cycles 300000 --dump Results 6
**   fpga/build-sim/soc_sim build-fpga/SpiCheck.elf --cycles 300000 --dump Results 6 --spi-loop
*/
#include "io.h"
#include "uart.h"

#define CR0_8BIT   0x0007u
#define CR0_16BIT  0x000fu
#define CR0_MODE3  0x00c0u               /* SPO and SPH */
#define CR0_SCR(n) ((UINT32)(n) << 8)
#define CR1_LBM    1u
#define CR1_SSE    2u

volatile UINT32 Results[6];

static void Text(const char *s) { while (*s) UartPut(*s++); }

static void Hex(UINT32 v, int digits)
{
  while (digits--)
     UartPut("0123456789abcdef"[v >> (4 * digits) & 15]);
}

static UINT32 failed;

static void Expect(int ok, int bit)
{
  if (!ok)
     failed |= 1u << bit;
}

/* Exchange: The frames sent, queued together so that the select holds over them where
** the mode allows, and as many taken back; FALSE if they never came. */
static int Exchange(const UINT16 *out, UINT16 *in, int n)
{
  UINT32 start = IoCycles();
  int i, got = 0;
  for (i = 0; i < n; i++)
     REG(SPI_DR) = out[i];
  while (got < n) {
     if (REG(SPI_SR) & SPI_SR_RNE)
        in[got++] = (UINT16)REG(SPI_DR);
     else if (IoCycles() - start > SOC_KHZ * 100)
        return 0;
  }
  while (REG(SPI_SR) & SPI_SR_BSY);
  return 1;
}

int main(void)
{
  static const UINT16 pattern[8] = {0x00, 0xff, 0xa5, 0x5a, 0x01, 0x80, 0x3c, 0xc3};
  static const UINT16 identify[4] = {0x9f, 0x00, 0x00, 0x00};
  static const UINT16 wide[2] = {0x9f00, 0xa55a};
  UINT16 in[8];
  UINT32 bytes, kind;
  int i, ok;
  __asm volatile ("csrw mcountinhibit, zero");

  /* Held in reset, as the RP2350's: nothing kept. Then let go. */
  REG(SPI_CPSR) = 2;
  Expect(REG(SPI_CPSR) == 0 && REG(SPI_SR) == 0, 0);
  REG(RESETS + ALIAS_CLR) = RESET_SPI0;
  while ((REG(RESETS_DONE) & RESET_SPI0) == 0);
  Expect(REG(SPI_SR) == 3, 1);

  /* Looped inside: eight frames, a bit every four cycles. */
  REG(SPI_CPSR) = 2;
  REG(SPI_CR0) = CR0_8BIT | CR0_SCR(1);
  REG(SPI_CR1 + ALIAS_SET) = CR1_LBM | CR1_SSE;
  ok = Exchange(pattern, in, 8);
  for (i = 0; ok && i < 8; i++)
     ok = in[i] == pattern[i];
  Expect(ok, 2);
  Expect(REG(SPI_SR) == 3 && (REG(SPI_RIS) & 1) == 0, 3);
  Results[1] = ok ? 8 : 0;

  /* The lines, mode 3: the identification, the select held over its four bytes. */
  REG(SPI_CR1) = 0;
  REG(SPI_CR0) = CR0_8BIT | CR0_MODE3 | CR0_SCR(1);
  REG(SPI_CR1) = CR1_SSE;
  Expect(Exchange(identify, in, 4), 4);
  bytes = (UINT32)in[0] << 24 | in[1] << 16 | in[2] << 8 | in[3];
  Results[3] = bytes;
  kind = bytes == 0xffef4018u ? 1 : bytes == 0x9f000000u ? 2 : 0;

  /* Mode 0, 16 bits: the command and the first byte of the answer in one frame. */
  REG(SPI_CR1) = 0;
  REG(SPI_CR0) = CR0_16BIT | CR0_SCR(1);
  REG(SPI_CR1) = CR1_SSE;
  Expect(Exchange(wide, in, 1), 5);
  Results[4] = in[0];
  Expect(in[0] == (kind == 1 ? 0xffefu : kind == 2 ? 0x9f00u : 0xffffu), 6);
  if (kind == 0)
     Expect(bytes == 0xffffffffu, 7);

  /* The jumper: the fastest rate, a bit every two cycles. */
  if (kind == 2) {
     REG(SPI_CR1) = 0;
     REG(SPI_CR0) = CR0_16BIT;
     REG(SPI_CR1) = CR1_SSE;
     Expect(Exchange(wide, in, 2) && in[0] == wide[0] && in[1] == wide[1], 8);
  }

  Results[2] = failed;
  Results[5] = kind;
  Text(failed ? "spi0 FAILED " : "spi0 ok, looped inside; on its lines ");
  if (failed)
     Hex(failed, 4);
  else if (kind == 1)
     Text("a flash, ef4018");
  else if (kind == 2)
     Text("a jumper");
  else
     Text("nothing");
  Text("\r\n");
  while ((UART_FR & (UART_FR_TXFE | UART_FR_BUSY)) != UART_FR_TXFE);   /* the line sent */
  Results[0] = 0x53504930u;
  for (;;);
}
