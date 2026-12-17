<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.svg">
    <img src="docs/images/banner-light.svg" alt="escapement-core — a RISC-V core that schedules Escapement's tasks itself" width="100%">
  </picture>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/RISC--V-RV32IMAC-283272" alt="RISC-V RV32IMAC">
  <img src="https://img.shields.io/badge/from-Hazard3%20v1.0--rc1-555555" alt="from Hazard3">
  <img src="https://img.shields.io/badge/FPGA-ECP5%20%C2%B7%20ULX3S-2f6f9f" alt="ECP5, ULX3S">
  <img src="https://img.shields.io/badge/runs-Escapement%200.2-a8742a" alt="runs Escapement 0.2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-3fb950" alt="Apache 2.0"></a>
</p>

<p align="center">
  <a href="docs/getting-started.md">Getting started</a> ·
  <a href="docs/architecture.md">Architecture</a> ·
  <a href="docs/edf.md">The scheduler</a> ·
  <a href="docs/xh3edf.md">Xh3edf reference</a> ·
  <a href="docs/umode.md">User mode</a> ·
  <a href="fpga/README.md">The SoC</a> ·
  <a href="docs/results.md">Results</a> ·
  <a href="ROADMAP.md">Roadmap</a>
</p>

**A RISC-V core, derived from [Hazard3](https://github.com/Wren6991/Hazard3), that
schedules the tasks of the [Escapement](https://github.com/beber007/escapement)
real-time kernel itself.**

- **EDF in hardware.** A unit in the core, Xh3edf, keeps each task's arrival, period
  and deadline, picks the ready task with the earliest deadline and raises it as an
  interrupt. The task runs as the interrupt's handler: no scheduler runs in software
  on the way.
- **Register windows.** Taking an interrupt switches to a fresh set of registers and
  saves none to memory.
- **Tasks in user mode.** A task, or the Forth at the console, runs in U-mode behind
  the PMP. A fault ends that task, not the system.
- **Measured, then run on a board.** A simulation bench calibrated to within 1.5 cycles
  of a Raspberry Pi Pico 2, then a two-core SoC on a ULX3S board that reproduces the
  simulation's cycle counts exactly.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/latency-dark.svg">
  <img src="docs/images/latency-light.svg" alt="From a task's arrival to its first instruction: 474 cycles on the RP2350's Hazard3 cores, 371 on its Cortex-M33, 23 on escapement-core, 9 when released a tick early" width="100%">
</picture>

<sub>The RP2350's figures were measured on a Pico 2 under Escapement's hard kernel
(Escapement's `docs/riscv.md`, 2026-11-06). The 23 cycles were measured on a ULX3S 85F
board (2026-12-16); the 9 cycles come from the simulation of the same SoC. All four
are in [docs/results.md](docs/results.md).</sub>

## Why it works

Escapement is a single-stack kernel: every task instance runs to completion, and a
preempted task waits under the one that preempted it. Tasks therefore nest exactly as
interrupt handlers do. escapement-core uses that: a task *is* an interrupt handler
whose priority is its deadline, and earliest-deadline-first (EDF) scheduling becomes
the way the core arbitrates interrupts. The kernel's ready queue, arrival queue, timer
driver and context switch reduce to one rule in hardware.
[docs/edf.md](docs/edf.md) explains the design.

## Try it

The simulation needs no board: [Yosys](https://github.com/YosysHQ/yosys) with its
CXXRTL backend, a C++17 compiler, a RISC-V GCC (`riscv64-elf-gcc`), and a checkout of
Escapement, whose latency test the images build unchanged.

```sh
brew install yosys riscv64-elf-gcc       # macOS; see docs/getting-started.md for others
git clone https://github.com/beber007/escapement ~/projects/escapement
git -C ~/projects/escapement checkout v0.2.0

make -C sim/rp2350                       # three benches: the RP2350's core, and this one
make -C sw/edf                           # the kernel over Xh3edf, and its test images
sim/rp2350/tb-edfw sw/edf/build/LatencyEDFW.elf --instances 30
```

The last command runs Escapement's own latency test on the core with the scheduler and
register windows, and prints a mean of about 22 cycles from a task's arrival to its
first instruction. [docs/getting-started.md](docs/getting-started.md) goes on from
there: checking a schedule against EDF, the simulated SoC, the Forth console.

On a ULX3S, [fpga/README.md](fpga/README.md) builds the SoC, loads it and runs
Escapement's own port or Escapement Forth at the console;
[fpga/BOARD-CHECKS.md](fpga/BOARD-CHECKS.md) is the procedure that checks a board.

## Results

Cycles from a task's arrival to its first instruction:

| Kernel and core | Where measured | Cycles |
|---|---|---:|
| Escapement, hard kernel, EDF in software, RP2350's Hazard3 core | Pico 2 | 474 |
| The same on the RP2350's Cortex-M33 core | Pico 2 | 371 |
| The same, Escapement v0.2.0, unchanged, on the SoC | ULX3S | 460.0 |
| Xh3edf | bench | 43.9 |
| Xh3edf and register windows | bench | 22.0 |
| Xh3edf and register windows | ULX3S | 23.0 |
| The same, released one tick early | bench | 8.3 |

The bench (`sim/rp2350`) models the RP2350's bus, with its wait states; the SoC has
none, so their figures differ by about a cycle. The figures shift by up to about 2.5
cycles with where the code sits in memory. On an ECP5 FPGA, Xh3edf adds about 9,100
logic cells to the core and lowers its maximum frequency by 20 %.
[docs/results.md](docs/results.md) gives every figure, its date and how it was
measured; [docs/verification.md](docs/verification.md) says how the scheduler was
checked.

## Status

Version 0.1. The scheduler, the register windows, the budgets and U-mode are built,
checked in simulation, and have run on a ULX3S 85F at 12.5 MHz and at 18.75 MHz, the
SoC's clock. Every check of `fpga/BOARD-CHECKS.md` passed on the board except the I2C
check, which has not been run for want of a sensor. The board gave the simulation's
cycle counts, and found one fault the simulation could not: the scheduler's time ran
on while the debugger halted the core. It now stops.

What the kernel over Xh3edf (`sw/edf`) does not implement of Escapement: the
(m,k)-firm and power-aware kernels, deadline-monotonic scheduling, Escapement's event
descriptors, tasks created or deleted while running, the second core, and the FIFO
queues and buffers. Escapement's own RISC-V port, which has them all, runs on the SoC
unchanged, scheduling in software.

Next: booting from the board's flash, then its SDRAM. [ROADMAP.md](ROADMAP.md) has the
order; [CHANGELOG.md](CHANGELOG.md) what each version holds.

## Aim

Neither the core nor the kernel is held back: the aim is the most efficient result,
and either may change as far as that takes, the kernel rewritten for this core if need
be. [docs/ideas.md](docs/ideas.md) gathers the changes considered, and
[docs/beyond.md](docs/beyond.md) the six ideas the design came from.

## In the repository

| Directory | What it holds |
|---|---|
| [`hazard3/`](hazard3) | Hazard3 at its tag v1.0-rc1, with the two fixes the RP2350 carries, the scheduler (`hdl/hazard3_edf.v`) and the register windows. Each file changed says so in its header. |
| [`sim/rp2350/`](sim/rp2350) | The bench: one core configured as the RP2350's, on a model of the chip's bus and peripherals, simulated with CXXRTL. |
| [`sim/unit/`](sim/unit), [`sim/fmax/`](sim/fmax) | A unit bench of the scheduler under a debugger's halt; a wrapper to place and route the core alone. |
| [`sw/edf/`](sw/edf) | The kernel over Xh3edf, with part of Escapement's API, and the test images. |
| [`sw/forth/`](sw/forth) | Escapement Forth's platform for the SoC. |
| [`fpga/`](fpga) | The two-core SoC, its simulation (`soc_sim`), and the ULX3S board files. |
| [`tools/`](tools) | The checkers, the mutation script, the board runner. |
| [`docs/`](docs) | The documentation; [docs/README.md](docs/README.md) is its index. |

## Documentation

| To | Read |
|---|---|
| run it in simulation | [docs/getting-started.md](docs/getting-started.md) |
| see how the parts fit | [docs/architecture.md](docs/architecture.md) |
| understand the scheduler | [docs/edf.md](docs/edf.md) |
| program against it: CSRs, bits, rules | [docs/xh3edf.md](docs/xh3edf.md) |
| run tasks in U-mode | [docs/umode.md](docs/umode.md) |
| build the SoC and use a board | [fpga/README.md](fpga/README.md), [fpga/BOARD-CHECKS.md](fpga/BOARD-CHECKS.md) |
| know how it was verified, and the figures | [docs/verification.md](docs/verification.md), [docs/results.md](docs/results.md) |
| look up a term | [docs/glossary.md](docs/glossary.md) |
| contribute | [CONTRIBUTING.md](CONTRIBUTING.md) |

## Licence and credits

escapement-core is under the Apache License 2.0: see [LICENSE](LICENSE) and
[NOTICE](NOTICE).

The core is [Hazard3](https://github.com/Wren6991/Hazard3) by Luke Wren, the processor
of the Raspberry Pi RP2350, at its tag v1.0-rc1, under the Apache License 2.0
(`hazard3/LICENSE`). Everything here stands on it: its interrupt controller, its
debug module, its ECP5 JTAG transport, its documentation. The kernel's interrupt
handler derives, through Escapement, from the pico-sdk's, under the BSD 3-Clause
licence kept in `sw/edf/edf_a.S`. The board's pin constraints come from
[emard/ulx3s](https://github.com/emard/ulx3s).
