/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** A pin's edge that releases a task of the kernel (EDF_DEVICES, OSSetDeviceHandler): the
** periodic task 0, every 50 ticks, raises GPIO 2 and lowers it again; its rising edge,
** on IO_IRQ_BANK0, line 21, preempts it, and the device's handler acknowledges the edge
** and releases the event-driven task 1, of a deadline earlier than task 0's, which then
** runs before task 0 goes on. Each edge must give one handler's call and one instance
** of task 1, with the pin still high; Latency, the cycles from the write that raises
** the pin to task 1's first instruction, must be the same at each edge.
**
** Results: the marker 0x44455654, written last, the edges, the instances of task 1, a
** bit a failed check, 0 when all pass, then the least and the most latency. For the
** SoC only (make -C sw/edf fpga):
**
**   fpga/build-sim/soc_sim build-fpga/DeviceTask.elf --cycles 300000 --dump Results 6
*/
#include "io.h"

#define PIN     2
#define EDGES   20

volatile UINT32 Results[6];
static volatile UINT32 Edges, Runs, Failed, Raised, Least = ~0u, Most;
static INT32 EventSlot;

/* Device: The edge acknowledged, task 1 released. */
static void Device(void)
{
  UINT32 events = REG(IO_INTS(0));
  if (events != EDGE_HIGH(PIN))
     Failed |= 1;
  REG(IO_INTR(0)) = events;
  Edges += 1;
  OSReleaseTask(EventSlot);
}

static void Task1(void *argument)
{
  UINT32 latency = IoCycles() - Raised;
  (void)argument;
  if (latency < Least)
     Least = latency;
  if (latency > Most)
     Most = latency;
  if (!(REG(GPIO_IN) & 1u << PIN))
     Failed |= 2;
  Runs += 1;
  if (Runs != Edges)
     Failed |= 4;
  OSEndTask();
}

static void Task0(void *argument)
{
  (void)argument;
  if (Edges < EDGES) {
     UINT32 runs = Runs;
     Raised = IoCycles();
     REG(GPIO_OUT_SET) = 1u << PIN;
     for (volatile int i = 0; i < 20; i++)   /* the edge taken meanwhile */
        ;
     if (Runs != runs + 1)
        Failed |= 8;
     REG(GPIO_OUT_CLR) = 1u << PIN;
  }
  else if (Results[0] == 0) {
     Results[1] = Edges, Results[2] = Runs, Results[3] = Failed;
     Results[4] = Least, Results[5] = Most;
     Results[0] = 0x44455654u;
  }
  OSEndTask();
}

int main(void)
{
  REG(GPIO_OUT_CLR) = 1u << PIN;
  REG(GPIO_OE_SET) = 1u << PIN;
  REG(IO_CTRL(PIN)) = FUNCSEL_SIO;
  REG(IO_INTR(0)) = 0xffffffffu;
  REG(IO_INTE(0)) = EDGE_HIGH(PIN);
  OSCreateTask(Task0, 0, 50, 50, (void *)0);
  EventSlot = OSCreateEventTask(Task1, 10, (void *)1);
  if (!OSSetDeviceHandler(IRQ_IO_BANK0, Device))
     Failed |= 16;
  return OSStartMultitasking(NULL, NULL);
}
