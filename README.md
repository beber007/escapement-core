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
  <a href="docs/edf.md">The scheduler</a> ·
  <a href="docs/umode.md">User mode</a> ·
  <a href="fpga/README.md">The SoC</a> ·
  <a href="fpga/BOARD-CHECKS.md">Board checks</a> ·
  <a href="sim/rp2350">The RP2350 bench</a> ·
  <a href="docs/ideas.md">Roadmap</a> ·
  <a href="docs/beyond.md">Beyond</a>
</p>

**A RISC-V core, derived from [Hazard3](https://github.com/Wren6991/Hazard3), that
schedules the tasks of the [Escapement](https://github.com/beber007/escapement)
real-time kernel itself.**

- **EDF in hardware.** Xh3edf keeps each task's arrival, period and deadline, picks the
  ready task of the earliest deadline and raises it as an interrupt: the task runs as
  its handler, with no scheduler in software between.
- **Register windows.** Taking an interrupt saves no register to memory.
- **Tasks in user mode.** A task, or the console's Forth, runs in U-mode behind the
  PMP; a fault ends it, not the system.
- **Measured, then put on silicon.** A bench calibrated within 1.5 cycles of a Pico 2,
  then a ULX3S board that gives the bench's figures to the cycle.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/latency-dark.svg">
  <img src="docs/images/latency-light.svg" alt="From a task's arrival to its first instruction: 474 cycles on the RP2350's Hazard3 cores, 371 on its Cortex-M33, 23 on escapement-core, 9 when released a tick early" width="100%">
</picture>

<sub>The RP2350's figures were measured on a Pico 2 under Escapement's hard kernel
(Escapement's `docs/riscv.md`, 2026-11-06); escapement-core's on a ULX3S 85F
(2026-12-16) and, released early, on the bench (`docs/edf.md`, "Measured").</sub>

## Try it

```sh
brew install yosys
make -C sim/rp2350                       # the benches: the RP2350's core, and this one
make -C sw/edf                           # the kernel over Xh3edf and its checks
sim/rp2350/tb-edfw sw/edf/build/LatencyEDFW.elf --instances 30   # some 3 min: mean 21.9
```

On a ULX3S, `fpga/README.md` builds the SoC, loads it and runs Escapement's own port,
or Escapement Forth at the console.

## Aim

Neither the core nor the kernel is held back (decided by the user on 2026-12-12): the
aim is the most efficient result, and either may change as far as it takes, the kernel
rewritten for this core if that is what it takes. `docs/ideas.md` gathers the next
changes, and `docs/beyond.md` six that go further.

## Status

Step 1, on the bench: the core schedules the tasks (`docs/edf.md`). Xh3edf, an
earliest-deadline-first scheduler in the core, releases the tasks, picks the one to run
and preempts, and each task runs as the handler of an interrupt. With register
windows, the handler no longer saves the interrupted code's registers. With an early
release, a task starts within 9 cycles of its arrival. From the arrival to the task, on the bench, 2026-12-15:

| | Cycles |
|---|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF, the core as on the RP2350 | 480.9 |
| Cortex-M33 of the same chip, measured on the Pico 2 | 371 |
| Xh3edf, with `sw/edf`, Escapement's `LatencyPico2.c` unchanged | 43.9 |
| Xh3edf and register windows | 22.0 |
| the same, released one tick early | 8.3 |

The first two Xh3edf rows count from the idle loop's last timestamp, as Escapement's
`LatencyPico2` does; the last counts from the arrival tick, on which basis the two
above are 40.0 and 20.0. All three shift by up to about 2.5 cycles depending on where
the code sits in memory (`docs/edf.md`, "Measured"). On an ECP5 FPGA, Xh3edf lowers
the core's maximum frequency by 20 % on the mean of three placements
(`docs/edf.md`, "Cost").

On a ULX3S 85F board, 2026-12-16, the SoC of `fpga/` at 12.5 MHz, then at 18.75 MHz, its
clock since, gave the simulation's figures to the cycle: 23.0 cycles from the arrival to
the task with register windows, 460.0 for Escapement's own `LatencyPico2`. Every check
of `fpga/BOARD-CHECKS.md` passed but the I2C, which waits for a sensor: the schedule
against EDF, the overruns, the budgets, the watchdog and an hour without error at each
clock, U-mode and the PMP, Escapement Forth at the console, and Escapement's port across
the two cores, its litmus tests past the 100,000 rounds the simulation could not reach.
The board found one fault the simulation could not: the unit's time ran on while the
debugger halted the core, so that every halt overran the periodic tasks. It now stops
(`fpga/README.md`, "On the board").

`tools/check_edf.py` checks the schedule against EDF over two hyperperiods of six
periodic tasks and one event-driven task, then two event-driven tasks that share
Escapement's total bandwidth server, and `tools/edf_mutants.sh` checks that it
catches faults injected into the unit and the register windows.

Step 0: Hazard3 as on the RP2350, simulated, and calibrated on Escapement's
measurements of its Hazard3 cores.

`hazard3/` is Hazard3 at its tag v1.0-rc1 with the two fixes the RP2350 carries as
metal ECOs. `sim/rp2350/` is one core configured as the RP2350's (its datasheet, table
387) on a model of the chip's bus and of the peripherals an Escapement image touches:

```sh
brew install yosys
make -C sim/rp2350
sim/rp2350/tb LatencyPico2.elf --instances 30   # ARCH=riscv in Escapement's pico2
```

The Pico 2 measured the Hazard3 cores at 150 MHz, under the hard kernel and EDF
(`docs/riscv.md` of Escapement). On 2026-12-12 the bench ran the same images, built
again at the commits measured, means of 20 instances (the round, of 30):

| Image, Escapement's commit | Pico 2 | Bench | Without contention |
|---|---:|---:|---:|
| `LatencyPico2`, de4661f (2026-11-06) | 474 | 474.0 | 469.1 |
| the same with the counters of the round | 531 | 532.5 | 523.0 |
| its scheduling round, in those counters | 231 | 232.3 | 224.0 |
| `SuspendPico2` of 30fe275, the hard kernel of abdce7c | 307 | 305.5 | 304.0 |
| `SuspendPico2`, the hard kernel of #102, 30fe275 (2026-11-21) | 555 | 553.5 | 549.0 |

The bench comes within 1.5 cycles of the chip in each, once it models what the datasheet
says of the bus: an APB access takes three cycles to read and four to write (2.1.4),
and the core's instruction and data ports, two managers of one priority, take turns on
an SRAM bank both reach at once (2.1.1), SRAM0-3 and SRAM4-7 striped on the address's
bits 3:2 (2.2.3). Without that contention (`--no-contention`) it counted 3 to 8 cycles
fewer. `LatencyPico2` of v0.2.0-rc1 (e94b33b), which the chip has not run, counts 480.9.

## Licence

Apache License 2.0 (`LICENSE`). Hazard3 keeps its own notice: `NOTICE`.
