# Architecture

How the parts of escapement-core fit together: the core and what was added to it,
the kernel, the two simulations, the SoC and the tools. Each part has its own page;
this one is the map.

- [The idea in one paragraph](#the-idea-in-one-paragraph)
- [The parts](#the-parts)
- [The core](#the-core)
- [From an arrival to a task](#from-an-arrival-to-a-task)
- [The kernel](#the-kernel)
- [Three ways to run an image](#three-ways-to-run-an-image)
- [The SoC](#the-soc)
- [Three ways to run Escapement](#three-ways-to-run-escapement)
- [The three projects](#the-three-projects)

## The idea in one paragraph

[Escapement](https://github.com/beber007/escapement) is a real-time kernel in which
all tasks share one stack and every task instance runs to completion. Tasks therefore
nest last in, first out, exactly as interrupt handlers do. escapement-core makes the
task a handler: a unit in the core holds the tasks' timing, releases them, picks the
ready one with the earliest deadline and raises an interrupt when it must preempt.
The scheduler that Escapement runs in software, some 480 cycles from an arrival to
its task on the RP2350's Hazard3, becomes interrupt arbitration, some 22 cycles.

## The parts

```
                          Escapement's examples, Escapement Forth
                                         |
                 +-----------------------+-----------------------+
                 |                                               |
        over Xh3edf: Escapement's target            Escapement's own RISC-V port
        for this core; sw/edf, the test kernel      (scheduling in software)
                 |                                               |
                 +-----------------------+-----------------------+
                                         |
      hazard3/: Hazard3 v1.0-rc1 + Xh3edf + register windows + U-mode support
                                         |
            +----------------------------+----------------------------+
            |                            |                            |
   sim/rp2350: the bench        fpga/soc_sim: the SoC          fpga/: the SoC
   one core on a model of       simulated, two cores,          on a ULX3S 85F,
   the RP2350's bus             no wait states                 18.75 MHz
```

| Directory | Part | Page |
|---|---|---|
| `hazard3/` | the core | [edf.md](edf.md), [xh3edf.md](xh3edf.md), [umode.md](umode.md) |
| `sw/edf/` | the kernel over Xh3edf and the test images | [sw/edf/README.md](../sw/edf/README.md) |
| `sw/forth/` | Escapement Forth's platform for the SoC | [sw/forth/README.md](../sw/forth/README.md) |
| `sim/rp2350/` | the bench | [sim/rp2350/README.md](../sim/rp2350/README.md) |
| `sim/unit/`, `sim/fmax/` | unit benches of the scheduler; a wrapper to place and route the core alone | [sim/README.md](../sim/README.md) |
| `fpga/` | the SoC, its simulation, the board | [fpga/README.md](../fpga/README.md) |
| `esp32/` | the console over Bluetooth, on the board's ESP32 | [esp32/README.md](../esp32/README.md) |
| `tools/` | the checkers and runners | [tools/README.md](../tools/README.md) |

## The core

`hazard3/` is [Hazard3](https://github.com/Wren6991/Hazard3) at its tag v1.0-rc1
(commit 86fc4e3), the version of the RP2350's cores, with the two fixes the RP2350
carries as metal ECOs (upstream commits 2f6e983 and af08c0b; RP2350 datasheet,
3.8.1.1). It is a 3-stage RV32 core with machine and user modes, a PMP, and Xh3irq,
an interrupt controller with 16 preemption levels.

Configured as the RP2350's cores are (`sim/rp2350/config_rp2350.vh`), it implements
RV32IMAC with Zba, Zbb, Zbs, Zbkb, Zcb, Zcmp, Zicsr and Zifencei, and Hazard3's own
Xh3bextm, Xh3irq, Xh3pmpm and Xh3power.

escapement-core adds the things below. All are off unless configured and enabled, and
with them off the core runs existing software, Escapement's port included,
unchanged.

| Addition | Where | Parameter | Enabled by |
|---|---|---|---|
| Xh3edf, the scheduler unit | `hdl/hazard3_edf.v`, instantiated in `hazard3_csr.v` | `EXTENSION_XH3EDF`, `EDF_SLOTS`, `EDF_IRQ_BASE`, `EDF_BUDGET_BITS` | `EDFCTRL` bit 0 |
| its deadline-monotonic priorities | `hdl/hazard3_edf.v` | `EDF_DM` | `EDFCTRL` bit 3 |
| its (m,k)-firm slots | `hdl/hazard3_edf.v` | `EDF_MK` | `EDFMK` |
| register windows | `hdl/hazard3_core.v`, `hazard3_csr.v` | `REGFILE_WINDOWS` | `MWINDOWS` bit 0 |
| U-mode support: KEEP, the `ecall` that pushes nothing, the time readable from U-mode | `hdl/hazard3_csr.v`, `hazard3_edf.v` | | `MWINDOWS` bit 1, `EDFCTRL` bit 2 |

Other changes serve the FPGA's clock, with no cycle added:

- `IRQ_IMPLEMENTED` (`hazard3_irq_ctrl.v`) keeps logic only for the interrupt lines
  that exist;
- the load and store stall waits on the bus, not on the PMP's check
  (`hazard3_core.v`, `hazard3_cpu_1port.v`, `hazard3_cpu_2port.v`);
- a hardwired PMP region's `pmpaddr` is read only (`hazard3_pmp.v`);
- Xh3edf and Xh3irq merge a CSR write with their own read.

Every file changed says so in its header, with the date. Nothing else under
`hazard3/` is touched: its documentation, tests and example SoC are as imported.

The configuration used throughout is `sim/rp2350/config_rp2350.vh`: the RP2350's
values (its datasheet, table 387), with the defines below.

| Define | Effect |
|---|---|
| `ESCAPEMENT_EDF` | Xh3edf, 8 slots, 80 interrupt lines instead of 52 |
| `ESCAPEMENT_DM` | the unit's deadline-monotonic priorities, `EDF_DM` |
| `ESCAPEMENT_MK` | the unit's (m,k)-firm slots, `EDF_MK`; neither `tb` nor `tb-edf` has them |
| `ESCAPEMENT_WINDOWS` | 16 register windows, the register file without a reset |
| `ESCAPEMENT_FPGA` | for the SoC: only the interrupt lines it has, PMP regions 4 to 10 off, two breakpoints |

## From an arrival to a task

What happens when a periodic task's arrival comes, with windows on:

1. **The unit releases the slot.** The time reaches the slot's arrival. The slot
   becomes ready, its absolute deadline is set, its next arrival moves a period on.
2. **The unit selects.** Among the ready slots it picks the earliest deadline, and
   compares it with the deadline of the task on top of its stack.
3. **The unit requests.** If the slot preempts, the unit raises the interrupt line
   of the stack's depth. Xh3irq gives that line a priority above the running task's.
4. **The core traps.** It switches to the next register window. No register is saved
   to memory.
5. **The handler claims.** It reads `meinext`, then `EDFNEXT`, which pushes the slot
   on the unit's stack and returns its number, and calls the task with interrupts on.
6. **The task runs** as a C function, and returns.
7. **The handler ends it.** It writes `EDFDONE`, and reads `EDFNEXT` again: another
   task that now preempts starts at once. Otherwise it returns with `mret`, which
   switches back a window.

Steps 1 to 5 take about 22 cycles. With early release the unit does steps 1 to 5
before the arrival, and the handler waits for the arrival's tick: about 8 cycles.

An overrun, or a budget spent, takes another road: the unit raises the core's timer
interrupt, whose handler calls the kernel's hook.

## The kernel

`sw/edf/` is a small kernel over Xh3edf, which checks the unit and measures it. Its
periodic tasks take the calls of Escapement's hard kernel, and it adds event-driven
tasks, budgets and U-mode tasks. Its work
is to fill the slots, start the time, and provide the two handlers. It holds no
queue and makes no scheduling decision. [edf.md](edf.md), "The kernel", describes
it.

## Three ways to run an image

| | The bench | The simulated SoC | The board |
|---|---|---|---|
| Where | `sim/rp2350/tb`, `tb-edf`, `tb-edfw` | `fpga/build-sim/soc_sim` | a ULX3S 85F, through `tools/fpga_run.py` |
| Models | one core, the RP2350's bus with its wait states and contention, TIMER0 | the whole SoC, two cores, UART, I2C devices, the flash and the SDRAM | |
| Images | `sw/edf/build/` | `sw/edf/build-fpga/`, `build-port/`, `sw/forth/build/` | the same as the simulated SoC |
| Memory | 520 KiB of SRAM | 64 KiB of SRAM, 32 MiB of SDRAM, 16 MiB of flash | the same |
| Tick | 150 cycles | 150 cycles, 8 us at 18.75 MHz | the same |
| Speed | | some 32,000 cycles a second | 18.75 million |

All three print an image's results in one format: `NAME: VALUE` for a symbol, `dump
NAME INDEX VALUE` for an array, and a `Results:` line for the latency images. The
checkers in `tools/` read that format from any of them.

The bench exists to compare with the RP2350: it is calibrated against a Pico 2
([results.md](results.md#calibration-of-the-bench)). The simulated SoC exists to
predict the board, cycle for cycle.

## The SoC

`fpga/` builds two cores, 64 KiB of SRAM they share, and peripherals at the RP2350's
addresses with the RP2350's registers: a PL011 UART, two I2C controllers, TIMER0,
SIO with the GPIO and the FIFOs between the cores, IO_BANK0's interrupts, the PWM,
SPI0, the watchdog, and as much of the clocks and resets as software waits on. The
board's flash is read through the QMI's XIP, where the RP2350 has its own, and its
SDRAM sits behind a cache where the RP2350 puts its PSRAM; a boot ROM starts an image
from the flash. The aim is that code for a Pico 2 runs on it
unchanged. [fpga/README.md](../fpga/README.md) describes it.

## Three ways to run Escapement

The SoC runs Escapement three ways, which the results always tell apart:

- **`sw/edf`, the test kernel: over Xh3edf.** The core schedules. Only the part of the
  API described above exists. This is where the 23 cycles come from.
- **`make -C sw/edf port`: Escapement's own RISC-V port**, built by Escapement's
  Makefile, unchanged but for the size of the SRAM in its linker script. It runs the
  hard kernel whole, or the soft kernel, on both cores, and schedules in software:
  460 cycles for the hard kernel. Xh3edf and the windows stay off.
- **`make -C sw/edf target`: Escapement's target for this core**, its
  `KERNEL=XH3EDF`. It gives only the scheduling to Xh3edf and keeps the rest of the hard
  kernel's API: 68 cycles, 39 with the windows, on the board since the
  night of 2026-12-24. It takes deadline-monotonic priorities too, and the soft kernel's
  API with `FIRM=1`, as `make -C sw/edf firm-checks` builds it.

The second is the reference: it shows the SoC is a faithful RP2350 for the kernel's
purposes, and gives the software figure on the same hardware. The third is the one to
write an application on, though still experimental. The first stays to test the unit,
with what the third does not take: strict ties and event-driven tasks in U-mode.

## The three projects

escapement-core depends on two other repositories at build time:

| Project | Used for | Found in |
|---|---|---|
| [Escapement](https://github.com/beber007/escapement) | `LatencyPico2.c`, built against `sw/edf`; its whole port, for `make port`, `make target`, `make checks` and `make firm-checks`, and under `sw/forth` | `ESCAPEMENT`, by default `~/projects/escapement` |
| [escapement-forth](https://github.com/beber007/escapement-forth) | the Forth's sources, for `sw/forth` | `FORTH`, by default `~/projects/escapement-forth` |

`sw/deps.mk` pins the commit of each, on its main. The Makefiles check that the
checkouts hold those commits with nothing changed, and warn if not; with `STRICT=1`
they stop. Published figures
are meant to come from the pinned versions, and `tools/fpga_run.py` prints the three
commits beside a board run, so that a figure always goes with the versions it was
measured on.
