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
real-time kernel in hardware.**

- **EDF in hardware.** A unit in the core, Xh3edf, tracks each task's arrival, period
  and deadline. It picks the ready task with the earliest deadline and raises it as an
  interrupt. The task runs as the interrupt handler, with no software scheduler in
  between.
- **Register windows.** On an interrupt, the core switches to a fresh set of
  registers instead of saving the old ones to memory.
- **Tasks in user mode.** Tasks, and the Forth console, run in U-mode behind the PMP.
  A faulting task is stopped; the rest of the system keeps running.
- **Measured, then built.** A simulation bench matches a Raspberry Pi Pico 2 to within
  1.5 cycles. A two-core SoC on a ULX3S FPGA board then reproduces the simulated cycle
  counts exactly.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/latency-dark.svg">
  <img src="docs/images/latency-light.svg" alt="From a task's arrival to its first instruction: 474 cycles on the RP2350's Hazard3 cores, 371 on its Cortex-M33, 23 on escapement-core, 9 when released a tick early" width="100%">
</picture>

<sub>The RP2350's figures were measured on a Pico 2 under Escapement's hard kernel
(Escapement's `docs/riscv.md`, 2026-11-06). The 23 cycles were measured on a ULX3S 85F
board (2026-12-16); the 9 cycles come from the simulation of the same SoC (2026-12-15);
the image run on the board on 2026-12-25 gave 8.3, there and in the simulation. All are
in [docs/results.md](docs/results.md).</sub>

## Why it works

Escapement is a single-stack kernel: every task instance runs to completion, and a
preempted task waits until the task that preempted it finishes. Tasks therefore nest
exactly like interrupt handlers. escapement-core takes this literally: a task *is* an
interrupt handler whose priority is its deadline, so earliest-deadline-first (EDF)
scheduling becomes the way the core arbitrates interrupts. The kernel's ready queue,
arrival queue, timer driver and context switch all collapse into one rule in hardware.
[docs/edf.md](docs/edf.md) explains the design.

## Try it

No board is needed for the simulation. You need [Yosys](https://github.com/YosysHQ/yosys)
with its CXXRTL backend, a C++17 compiler, a RISC-V GCC (`riscv64-elf-gcc`), and a
checkout of Escapement, whose latency test is built unchanged.

```sh
brew install yosys riscv64-elf-gcc       # macOS; see docs/getting-started.md for others
git clone https://github.com/beber007/escapement-core && cd escapement-core
git clone https://github.com/beber007/escapement ~/projects/escapement
git -C ~/projects/escapement checkout $(sed -n 's/^ESCAPEMENT_REF *?= *//p' sw/deps.mk)

make -C sim/rp2350                       # three benches: the RP2350's core, and this one
make -C sw/edf                           # the kernel over Xh3edf, and its test images
sim/rp2350/tb-edfw sw/edf/build/LatencyEDFW.elf --instances 30
```

The last command runs Escapement's own latency test on the core with the scheduler
and register windows. It prints a mean of about 22 cycles from a task's arrival to its
first instruction. [docs/getting-started.md](docs/getting-started.md) continues from
there: checking a schedule against EDF, simulating the SoC, and using the Forth
console.

With a ULX3S board, [fpga/README.md](fpga/README.md) explains how to build and load
the SoC and run Escapement or Escapement Forth on it.
[fpga/BOARD-CHECKS.md](fpga/BOARD-CHECKS.md) is the step-by-step board check.

## Results

Cycles from a task's arrival to its first instruction:

| Kernel and core | Where measured | Cycles |
|---|---|---:|
| Escapement, hard kernel, EDF in software, RP2350's Hazard3 core | Pico 2 | 474 |
| The same on the RP2350's Cortex-M33 core | Pico 2 | 371 |
| The same, Escapement v0.2.0, unchanged, on the SoC | ULX3S | 460.0 |
| Escapement's kernel on Xh3edf, experimental | ULX3S | 68.0 |
| The same, with register windows | ULX3S | 39.0 |
| Xh3edf, under the test kernel | bench | 43.9 |
| Xh3edf and register windows | bench | 22.0 |
| Xh3edf and register windows | ULX3S | 23.0 |
| The same, released one tick early | bench | 8.3 |
| The same, released one tick early | ULX3S | 8.3 |

The bench (`sim/rp2350`) models the RP2350's bus and its wait states; the SoC has no
wait states, so the two can differ by about a cycle. All figures move by up to about 2.5
cycles depending on where the code sits in memory. On an ECP5 FPGA, Xh3edf without its
budgets added about 9,100 logic cells to the core and cost 20 % of its maximum frequency
(2026-12-13).
[docs/results.md](docs/results.md) lists every figure with its date and method, and
[docs/verification.md](docs/verification.md) explains how the scheduler was
verified.

## Status

Version 0.2. The scheduler, register windows, budgets and U-mode support are built,
verified in simulation, and run on a ULX3S 85F at 18.75 MHz, the SoC's clock (and
earlier at 12.5 MHz). Escapement's own kernel runs on the scheduler, still experimental:
68.0 cycles on the board, 39.0 with the register windows. The steps of
`fpga/BOARD-CHECKS.md` passed on the board, but the pins' timing under a logic analyser,
not done; the I2C passed from the Forth, with a Grove hub's SHT4x, ADXL345 and display,
on 2026-12-17. The board matched the simulated cycle counts, and found one bug the
simulation could not: the scheduler's clock kept running while the debugger halted the
core. It now stops.

The test kernel over Xh3edf (`sw/edf`) does not implement these parts of Escapement: the
(m,k)-firm and power-aware kernels, deadline-monotonic scheduling, event descriptors,
deleting tasks at run time, the second core, and the FIFO queues and buffers.
Escapement's kernel on Xh3edf has the event descriptors, the live tasks, the second core,
the queues and the buffers.
Escapement's own RISC-V port, which has all of them but the power-aware kernel, runs on
the SoC unchanged, with scheduling in software.

The SoC boots from the board's flash and uses its 32 MiB SDRAM through a cache;
Escapement Forth keeps its data there and saves its dictionary to the flash. A pin's
edge can release a task of the kernel. See [ROADMAP.md](ROADMAP.md) for the plan and
[CHANGELOG.md](CHANGELOG.md) for what each version contains.

## Aim

The aim is the most efficient result, so neither the core nor the kernel is frozen:
either may change as much as needed, up to rewriting the kernel for this core.
[docs/ideas.md](docs/ideas.md) collects the changes under consideration, and
[docs/beyond.md](docs/beyond.md) the six ideas the design started from.

## In the repository

| Directory | What it holds |
|---|---|
| [`hazard3/`](hazard3) | Hazard3 at its tag v1.0-rc1, with the two fixes the RP2350 carries, the scheduler (`hdl/hazard3_edf.v`) and the register windows. Each file changed says so in its header. |
| [`sim/rp2350/`](sim/rp2350) | The bench: one core configured as the RP2350's, on a model of the chip's bus and peripherals, simulated with CXXRTL. |
| [`sim/unit/`](sim/unit), [`sim/fmax/`](sim/fmax) | Unit benches of the scheduler: under a debugger's halt, the clear of a slot's releases, Escapement's scripts of its model; a wrapper to place and route the core alone. |
| [`sw/edf/`](sw/edf) | The test kernel over Xh3edf, with part of Escapement's API, and the test images. |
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
(`hazard3/LICENSE`). This project builds on all of it: its interrupt controller, its
debug module, its ECP5 JTAG transport and its documentation. The kernel's interrupt
handler is derived, through Escapement, from the pico-sdk's, under the BSD 3-Clause
licence kept in `sw/edf/edf_a.S`. The board's pin constraints come from
[emard/ulx3s](https://github.com/emard/ulx3s).
