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

Step 0: Hazard3 as on the RP2350, simulated, and to be calibrated on Escapement's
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
again at the commits measured, the APB accesses taking the datasheet's three cycles to
read and four to write; each figure is the mean of 20 instances:

| Image, Escapement's commit | Pico 2 | Bench |
|---|---:|---:|
| `LatencyPico2`, de4661f (2026-11-06) | 474 | 469.1 |
| the same with the counters of the round | 531 | 523.0 |
| `SuspendPico2` of 30fe275, the hard kernel of abdce7c | 307 | 304.0 |
| `SuspendPico2`, the hard kernel of #102, 30fe275 (2026-11-21) | 555 | 549.0 |

The bench counts 3 to 8 cycles fewer than the chip: the calibration is not done. What
it leaves out, such as the contention of the core's own instruction and data ports on
one SRAM bank (datasheet, 2.1.1, 2.2.3), is yet to be weighed. `LatencyPico2` of
v0.2.0-rc1 (e94b33b), which the chip has not run, counts 475.9; with one APB wait state
less, 469.1; with one more, 481.1.

## Licence

Apache License 2.0 (`LICENSE`). Hazard3 keeps its own notice: `NOTICE`.
