/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The SoC's I2C controllers, checked from C as Escapement Forth's examples/i2c.fs drives
** them: each port taken out of reset and set for 100 kHz with a Pico 2's counts, its bus
** scanned, then a measure of the SHT4x at $44 read and its CRCs checked, and the ADXL345's
** id read at $53, then two of its registers, a restart between. Prints one line a
** port. For the SoC only (make -C sw/edf fpga):
** fpga/build-sim/soc_sim build-fpga/I2cCheck.elf.
*/
#include "Escapement.h"
#include "uart.h"

#ifndef SOC_KHZ
#define SOC_KHZ       18750u      /* the SoC's clock, fpga/clock.mk */
#endif
#define REG(a)        (*(volatile UINT32 *)(a))
#define RESETS        0x40020000u
#define CLR           0x3000u
#define I2C(port)     (0x40090000u + (port) * 0x8000u)
#define IC_CON        0x00
#define IC_TAR        0x04
#define IC_DATA_CMD   0x10
#define IC_FS_HCNT    0x1c
#define IC_FS_LCNT    0x20
#define IC_RAW        0x34
#define IC_CLR_ABRT   0x54
#define IC_ENABLE     0x6c
#define IC_STATUS     0x70
#define IC_RXFLR      0x78
#define IC_SDA_HOLD   0x7c
#define IC_ABRT_SRC   0x80
#define IC_SPKLEN     0xa0

static void Text(const char *s) { while (*s) UartPut(*s++); }

static void Hex(UINT32 v, int digits)
{
  while (digits--)
     UartPut("0123456789abcdef"[v >> (4 * digits) & 15]);
}

static UINT32 Cycles(void)
{
  UINT32 c;
  __asm volatile ("csrr %0, mcycle" : "=r"(c));
  return c;
}

static void Wait(UINT32 us)
{
  UINT32 start = Cycles();
  while (Cycles() - start < us * SOC_KHZ / 1000);
}

static void Setup(UINT32 i2c, int port)
{
  UINT32 mask = (16u << port) | 512u;
  REG(RESETS + CLR) = mask;
  while ((REG(RESETS + 8) & mask) != mask);
  REG(i2c + IC_ENABLE) = 0;
  REG(i2c + IC_CON) = 0x65;
  REG(i2c + IC_FS_HCNT) = 600;
  REG(i2c + IC_FS_LCNT) = 900;
  REG(i2c + IC_SPKLEN) = 900 / 16;
  REG(i2c + IC_SDA_HOLD) = 600 / 13 + 1;
  REG(i2c + IC_ENABLE) = 1;
}

static void To(UINT32 i2c, UINT32 address)
{
  REG(i2c + IC_ENABLE) = 0;
  REG(i2c + IC_TAR) = address;
  REG(i2c + IC_ENABLE) = 1;
}

/* Present: one byte 0 written, as i2c.fs's present?; 1 if acknowledged, 0 if not,
** -1 if the controller never came back. */
static int Present(UINT32 i2c, UINT32 address)
{
  UINT32 start = Cycles();
  To(i2c, address);
  REG(i2c + IC_DATA_CMD) = 0x200;
  while (Cycles() - start < SOC_KHZ * 10) {
     int aborted = (REG(i2c + IC_RAW) & 0x40) != 0;
     UINT32 status = REG(i2c + IC_STATUS);
     if (aborted) {
        int noack = REG(i2c + IC_ABRT_SRC) & 1;
        (void)REG(i2c + IC_CLR_ABRT);
        return !noack;
     }
     if ((status & 4) && !(status & 32))
        return 1;
  }
  return -1;
}

static UINT8 Crc8(const UINT8 *b)
{
  UINT8 crc = 0xff;
  int i, k;
  for (i = 0; i < 2; i++) {
     crc ^= b[i];
     for (k = 0; k < 8; k++)
        crc = crc & 0x80 ? (UINT8)(crc << 1 ^ 0x31) : (UINT8)(crc << 1);
  }
  return crc;
}

int main(void)
{
  int port;
  __asm volatile ("csrw mcountinhibit, zero");   /* Hazard3 starts with it counting not */
  for (port = 0; port < 2; port++) {
     UINT32 i2c = I2C(port), a, start;
     UINT8 b[6];
     int i, found;
     Setup(i2c, port);
     Text("i2c");
     UartPut('0' + port);
     Text(" found");
     for (a = 8; a < 0x78; a++) {
        found = Present(i2c, a);
        if (found) {
           UartPut(' ');
           if (found < 0)
              Text("stuck at ");
           Hex(a, 2);
        }
        if (found < 0)
           break;
     }
     To(i2c, 0x44);
     REG(i2c + IC_DATA_CMD) = 0x2fd;
     Wait(10000);
     for (i = 0; i < 5; i++)
        REG(i2c + IC_DATA_CMD) = 0x100;
     REG(i2c + IC_DATA_CMD) = 0x300;
     start = Cycles();
     while (REG(i2c + IC_RXFLR) < 6 && Cycles() - start < SOC_KHZ * 10);
     Text(", sht4x");
     if (REG(i2c + IC_RXFLR) < 6)
        Text(" no measure");
     else {
        for (i = 0; i < 6; i++)
           b[i] = (UINT8)REG(i2c + IC_DATA_CMD);
        UartPut(' ');
        Hex(b[0] << 8 | b[1], 4);
        UartPut(' ');
        Hex(b[3] << 8 | b[4], 4);
        Text(Crc8(b) == b[2] && Crc8(b + 3) == b[5] ? " crc ok" : " crc bad");
     }
     To(i2c, 0x53);
     REG(i2c + IC_DATA_CMD) = 0x00;
     REG(i2c + IC_DATA_CMD) = 0x300;
     start = Cycles();
     while (REG(i2c + IC_RXFLR) < 1 && Cycles() - start < SOC_KHZ * 10);
     Text(", adxl345 id ");
     Hex(REG(i2c + IC_RXFLR) ? REG(i2c + IC_DATA_CMD) & 0xff : 0, 2);
     /* A read, then a restart and another: the first byte not acknowledged, so that the
     ** device lets SDA go for the restart. Registers $00 and $01: E5 and 00. */
     REG(i2c + IC_DATA_CMD) = 0x00;
     REG(i2c + IC_DATA_CMD) = 0x100;
     REG(i2c + IC_DATA_CMD) = 0x700;
     start = Cycles();
     while (REG(i2c + IC_RXFLR) < 2 && Cycles() - start < SOC_KHZ * 10);
     Text(", restart");
     while (REG(i2c + IC_RXFLR) > 0) {
        UartPut(' ');
        Hex(REG(i2c + IC_DATA_CMD) & 0xff, 2);
     }
     Text("\r\n");
  }
  Text("done\r\n");
  for (;;);
}
