# escapement-core

A RISC-V core derived from [Hazard3](https://github.com/Wren6991/Hazard3), shaped for
the [Escapement](https://github.com/beber007/escapement) real-time kernel. It is
simulated first, then put on an FPGA.

Escapement runs on the RP2350's Hazard3 cores, which take 474 cycles from a timer's
alarm to the task it releases, where the chip's Cortex-M33 cores take 371
(`docs/riscv.md` of Escapement, 2026-11-06). This core asks what a few changes made
for the kernel would give, each one measured:

- a register file per level of preemption, so that taking an interrupt saves no
  register to memory;
- a load-reserved/store-conditional pair whose reservation the kernel's lock-free
  queues can rely on;
- a trace of the scheduler's events, read without stopping the core.

The kernel stays as it is: the core comes in below its RISC-V port.

## Status

Step 0: Hazard3 as on the RP2350 (`hazard3/`, its tag v1.0-rc1, unchanged), to be
simulated with minimal models of the RP2350's timer, SIO and clocks, and calibrated on
Escapement's `LatencyPico2`.

## Licence

Apache License 2.0 (`LICENSE`). Hazard3 keeps its own notice: `NOTICE`.
