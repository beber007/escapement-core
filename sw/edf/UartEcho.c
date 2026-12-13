/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** The board's console, checked: a greeting, then each byte received sent back, its
** letters in capitals, from the idle loop while a periodic task counts its instances.
** For the SoC only (make -C sw/edf fpga): fpga/build-sim/soc_sim --input FILE.
*/
#include "Escapement.h"
#include "uart.h"

volatile UINT32 Instances;

static void Count(void *argument)
{
  (void)argument;
  Instances++;
  OSEndTask();
}

static void Echo(void)
{
  for (;;) {
     INT32 c = UartGet();
     if (c >= 'a' && c <= 'z')
        c -= 'a' - 'A';
     if (c >= 0)
        UartPut((char)c);
  }
}

int main(void)
{
  const char *greeting = "escapement-core\r\n";
  while (*greeting)
     UartPut(*greeting++);
  OSCreateTask(Count, 0, 100, 100, NULL);
  _OSIdleHook = Echo;
  return OSStartMultitasking(NULL, NULL);
}
