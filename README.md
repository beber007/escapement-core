<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.svg">
    <img src="docs/images/banner-light.svg" alt="escapement-core — a RISC-V core that schedules Escapement's tasks itself" width="100%">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/beber007/escapement-core/actions/workflows/sim.yml"><img src="https://github.com/beber007/escapement-core/actions/workflows/sim.yml/badge.svg?branch=main" alt="simulation"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-3fb950" alt="Apache 2.0"></a>
</p>

<p align="center">
  <a href="docs/getting-started.md">Run it, without a board</a> ·
  <a href="fpga/README.md">On an FPGA board</a> ·
  <a href="docs/edf.md">How it schedules</a> ·
  <a href="docs/results.md">Measurements</a> ·
  <a href="docs/README.md">Documentation</a>
</p>

A RISC-V core that schedules the tasks of a real-time kernel itself. It is
[Hazard3](https://github.com/Wren6991/Hazard3), the RISC-V core design in the
Raspberry Pi Pico 2, with a scheduler added in hardware for the
[Escapement](https://github.com/beber007/escapement) kernel.

A real-time task has a deadline, and often a period. EDF (earliest deadline first) runs
the ready task whose deadline is nearest. A kernel usually does this in software. Here a
unit of the core, Xh3edf, keeps the time and picks the task. If that task must run now,
the unit raises an interrupt, and the task runs as the interrupt's handler.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/latency-dark.svg">
  <img src="docs/images/latency-light.svg" alt="From a task's arrival to its first instruction, on a ULX3S board: 460 cycles with Escapement scheduling in software, 68 with the core scheduling, 39 with register windows too, 23 with the small test kernel and register windows" width="100%">
</picture>

<sub>All four on the same FPGA board, at 18.75 MHz, without user mode, which adds 10 to 12
cycles to Escapement's kernel here. [Results](docs/results.md#in-short) has the dates, and
the Pico 2's figures.</sub>

The core also has:

- **Register windows**: an interrupt gets a fresh set of registers, so the old ones are
  not saved to memory.
- **Budgets**: the core interrupts a task that exceeds its budget of time, and the kernel
  decides what follows.
- **Tasks in user mode**: memory protection stops a task from writing the kernel's memory.
  If the task faults, the kernel ends that run of it.

The price, on the FPGA: before the budgets were added, the scheduler added about 70 % to
the core's logic cells, and lowered its maximum frequency by about 20 %
([cost](docs/results.md#cost)).

## Try it

- In simulation, without a board: [getting started](docs/getting-started.md) measures the
  latency, then opens a console for the Forth language on the simulated system.
  Allow about an hour, mostly for compiling.
- On a ULX3S 85F, an FPGA board: [the SoC](fpga/README.md), a complete system on the
  FPGA, has two such cores. It has some of the Pico 2's peripherals, at the same
  addresses, with the registers that its software uses. It runs Escapement and
  [Escapement Forth](https://github.com/beber007/escapement-forth).

## Where it stands

The scheduler, the windows, the budgets and user mode work in simulation and on the
board. Escapement's own kernel, when it uses this scheduler, is still experimental. The
[roadmap](ROADMAP.md) says what is done, what is missing and what comes next.

This project is developed with the help of an AI, so what it writes is checked by other
means: a checker that replays recorded test schedules, faults put in on purpose, and the
board ([verification](docs/verification.md)).

## Licence and credits

escapement-core is under the [Apache License 2.0](LICENSE). The core is Hazard3 by Luke
Wren, at its tag v1.0-rc1, under the same licence. This project also uses
Hazard3's interrupt controller, debug module and JTAG transport for the ECP5. The
board's pin constraints come from [emard/ulx3s](https://github.com/emard/ulx3s).
[NOTICE](NOTICE) lists the code derived from others.
