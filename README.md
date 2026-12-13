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

`docs/ideas.md` gathers the others, and `docs/beyond.md` six that go further, as far as
a core whose interrupt controller schedules the tasks itself.

Neither the core nor the kernel is held back (decided by the user on 2026-12-12): the
aim is the most efficient result, and either may change as far as it takes, the kernel
rewritten for this core if that is what it takes.

## Status

Step 1, on the bench: the core schedules the tasks (`docs/edf.md`). An earliest-deadline-
first scheduler in the core, Xh3edf, releases the tasks, orders them by deadline and
preempts, and runs each as the handler of an interrupt; windows of registers spare the
handler its saves; a release anticipated starts the task on its tick. From the arrival
to the task, on the bench, 2026-12-13:

| | Cycles |
|---|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF, the core as on the RP2350 | 480.9 |
| Cortex-M33 of the same chip, measured on the Pico 2 | 371 |
| Xh3edf, with `sw/edf`, Escapement's `LatencyPico2.c` unchanged | 41.5 |
| Xh3edf and windows of registers | 24.5 |
| the same, the release a tick early: every instance | 10.0 |

`tools/check_edf.py` checks the schedule against EDF over two hyperperiods of seven
tasks, and `tools/edf_mutants.sh` that it catches faults put into the unit.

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
