# Documentation

The pages, by what you want to do. The order of the first table is a reading path
through the project.

## Read in order

| | Page | Kind |
|---|---|---|
| 1 | [The overview](../README.md) | what the project is, and its main figures |
| 2 | [Getting started](getting-started.md) | tutorial: build the simulators and measure the latency, without a board |
| 3 | [Architecture](architecture.md) | explanation: the parts and how they fit |
| 4 | [The scheduler unit](edf.md) | explanation: why a task can be a handler, the unit, register windows, early release, budgets |
| 5 | [Xh3edf reference](xh3edf.md) | reference: every register and bit |
| 6 | [U-mode](umode.md) | explanation: tasks and the Forth in user mode behind the PMP |
| 7 | [The SoC and the board](../fpga/README.md) | reference and how-to: memory map, peripherals, building, the simulated SoC |
| 8 | [Verification](verification.md) | how each part is checked, and what is not |
| 9 | [Results](results.md) | every measurement and its method |
| 10 | [Roadmap](../ROADMAP.md) | what comes next |

## How to

| To | See |
|---|---|
| run an image on the bench, profile it | [sim/rp2350/README.md](../sim/rp2350/README.md) |
| build the test kernel's images, or Escapement's for this core | [sw/edf/README.md](../sw/edf/README.md) |
| build and run Escapement Forth on the SoC | [sw/forth/README.md](../sw/forth/README.md) |
| build the bitstream, load it, run an image on a board | [fpga/README.md](../fpga/README.md#build-and-run) |
| check a board, step by step | [fpga/BOARD-CHECKS.md](../fpga/BOARD-CHECKS.md) |
| run a checker, the mutants, the timing of the core | [tools/README.md](../tools/README.md) |
| contribute | [CONTRIBUTING.md](../CONTRIBUTING.md) |

## Reference

| | |
|---|---|
| [xh3edf.md](xh3edf.md) | the scheduler unit's CSRs, `MWINDOWS`, the interrupts |
| [fpga/README.md](../fpga/README.md#memory-map) | the SoC's memory map and interrupt lines |
| [mk-firm.md](mk-firm.md) | the design of the (m,k)-firm tasks on the unit, and how each step was built |
| [glossary.md](glossary.md) | the terms |
| [sim/README.md](../sim/README.md) | the simulation directories |

## Background

| | |
|---|---|
| [ideas.md](ideas.md) | design notes: the ideas weighed, and studies of what to build next |
| [step9.md](step9.md) | the design of Escapement's own target for the unit, the roadmap's step 9 |
| [beyond.md](beyond.md) | the proposal the design came from, with what became of each idea |
| [history.md](history.md) | the project day by day, with the figures later ones replaced |
| [CHANGELOG.md](../CHANGELOG.md) | what each version holds |

Hazard3's own documentation is under [hazard3/doc](../hazard3/doc), as imported; it
does not describe escapement-core's additions.
