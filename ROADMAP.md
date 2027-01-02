# Roadmap

What is done, what comes next and in what order. The studies behind several of these
steps are in [docs/ideas.md](docs/ideas.md); what each version holds is in
[CHANGELOG.md](CHANGELOG.md).

## Where it stands

| Step | | Status |
|---|---|---|
| 0 | The RP2350's Hazard3 simulated and calibrated against a Pico 2 | done |
| | The scheduler in the core, register windows, early release, budgets | done |
| | A two-core SoC that runs Escapement's port unchanged | done |
| | Tasks and Escapement Forth in U-mode | done |
| 1 | The board: the simulation's figures on a ULX3S | done |
| 2 | A faster clock, set in one place: 18.75 MHz | done |
| 3 | Version 0.1, with the board's results | done, v0.1.0 |
| 4 | Starting from the flash | done |
| 5 | The board's SDRAM | done |
| 6 | Inputs and more peripherals | done |
| 7 | The console over Bluetooth | on the board |
| 8 | A Tiny Tapeout tile | planned |
| 9 | All of Escapement on the core's scheduler | done, experimental |
| 10 | Budgets, register windows and U-mode in Escapement's target | done, experimental |
| 11 | Escapement's other schedulers on the core | deadline-monotonic and (m,k)-firm done, experimental; the rest planned |

The step numbers are those the code's comments and the commit messages use.

### What works, and what is missing

The scheduler, register windows, budgets and U-mode support are built,
verified in simulation, and run on a ULX3S 85F at 18.75 MHz, the SoC's clock (and
earlier at 12.5 MHz). Escapement's own kernel runs on the scheduler, still experimental:
68.0 cycles on the board, 39.0 with the register windows. The steps of
[fpga/BOARD-CHECKS.md](fpga/BOARD-CHECKS.md) passed on the board, but the pins' timing
under a logic analyser, not done; the I2C passed from the Forth, with a Grove hub's
SHT4x, ADXL345 and display, on 2026-12-17. The board matched the simulated cycle counts,
and found one bug the simulation could not: the scheduler's clock kept running while the
debugger halted the core. It now stops.

The test kernel over Xh3edf (`sw/edf`) does not implement these parts of Escapement: the
power-aware kernel, event descriptors,
deleting tasks at run time, the second core, and the FIFO queues and buffers.
Escapement's kernel on Xh3edf has the event descriptors, the live tasks, the second core,
the queues and the buffers.
Escapement's own RISC-V port, which has all of them but the power-aware kernel, runs on
the SoC unchanged, with scheduling in software.

The SoC boots from the board's flash and uses its 32 MiB SDRAM through a cache;
Escapement Forth keeps its data there and saves its dictionary to the flash. A pin's
edge can release a task of the kernel.

## Aim

The aim is the most efficient result, so neither the core nor the kernel is frozen:
either may change as much as needed, up to rewriting the kernel for this core.
[docs/ideas.md](docs/ideas.md) collects the changes under consideration, and
[docs/beyond.md](docs/beyond.md) the six ideas the design started from.

## The steps to come

### 4. Starting from the flash

Done (on the board, 2026-12-17): the boot ROM starts an image from the flash, and the
Forth's `SAVE` keeps its dictionary there ([fpga/README.md](fpga/README.md#booting-from-the-flash)).

### 5. The board's SDRAM

Done (on the board, 2026-12-17): 32 MiB at 0x11000000, where the RP2350 puts its
PSRAM, behind a 4 KiB cache ([fpga/README.md](fpga/README.md#the-sdram)). The Forth's
data lies there at the Pico's sizes, 7 % slower than in the SRAM. The U-mode region
is then the SRAM's last 8 KiB, the kernel keeping 56 ([docs/umode.md](docs/umode.md)).

### 6. Inputs and more peripherals

Done: GPIO_IN reads the board's buttons and the pins driven, and the Forth reaches SIO
in U-mode through a system call; the pins' interrupts, the PWM and SPI0, checked on
the board on 2026-12-17 ([fpga/README.md](fpga/README.md#the-pins)). A pin's edge
releases a task of the kernel (`EDF_DEVICES`, [docs/edf.md](docs/edf.md#the-kernel)).
The Forth drives the PWM and SPI0 with escapement-forth's `examples/pwm.fs` and
`examples/spi.fs`, which run on a Pico 2 too.

### 7. The console over Bluetooth

Done, and used from the page on the board (2026-12-29). The ULX3S's ESP32 offers the Pico
W's Nordic UART service, which escapement-forth's page looks for, and passes the console
both ways ([esp32/README.md](esp32/README.md)). `fpga/soc_link.v` chooses between it and
the USB port, which comes first. The Forth sends the pins unasked, as the page expects over
Bluetooth.

### 8. A Tiny Tapeout tile

Not the SoC: a whole chip is out of reach for a small team, its cost is in the
memories, the pads, the clock and the test, and a mistake costs a shuttle. The tile
would hold the EDF unit alone, its tasks' deadlines in registers, driven from outside
over SPI, so that a microcontroller, or the board, runs the kernel against it. It
would show the scheduler in silicon.

To settle first: the tile's size against the unit's for a few tasks (yosys on the
shuttle's PDK, IHP or GF180), and which shuttle is open then. The tile fixes the map
of the unit's registers, so the new bits of `EDFCFG` ([docs/ideas.md](docs/ideas.md),
"Releases by time and by a device") are to be designed before it.

### 9. All of Escapement on the core's scheduler

Done for the hard kernel under EDF, still experimental in Escapement. Today the SoC runs
Escapement three ways
([docs/architecture.md](docs/architecture.md#three-ways-to-run-escapement)). Its own
RISC-V port runs the hard kernel whole, FIFOs and synchronous tasks included, but
schedules in software. And `sw/edf`, the test kernel, has the part of the API that
periodic tasks use, over Xh3edf. The third is this step's: Escapement's target for this
core, on its main since 2026-12-20, 68 cycles, and on the board since the night of
2026-12-24.

The plan:

1. The soft kernel on the SoC, as the software reference. Done: it runs on the board,
   573.0 cycles from the arrival to the task where the hard kernel takes 460.0.
2. A target for this core in Escapement itself, which keeps Escapement's API whole and
   gives only the scheduling to the core. Periodic tasks go to the slots, as now.
   Synchronous tasks and their events go to the unit's event-driven tasks.
   `OSCreateTaskLive` and `OSDeleteTaskLive` fill or empty a slot while it runs. The
   FIFOs, buffers and `OSMalloc` stay as they are. Budgets, U-mode and the windows
   are step 10. The Pico 2's examples would then all run on the hardware EDF, against
   their latencies in software.

The other schedulers, this plan's fourth item until 2026-12-22, are step 11.

The work is in Escapement's repository, through its pull requests, under
[escapement#207](https://github.com/beber007/escapement/issues/207). Its design, the
pull requests in order and the decisions taken are in [docs/step9.md](docs/step9.md).

### 10. Budgets, register windows and U-mode in Escapement's target

Done, still experimental. The three extensions step 9's plan kept for "later", a step of
their own since 2026-12-22
([escapement#238](https://github.com/beber007/escapement/issues/238)). One pull request
each in Escapement, run from its branch on the simulated SoC before its merge:

- the budgets of cycles;
- the register windows, after a new estimate: that target's tasks do not return, so the
  handler of `sw/edf` and its 23.0 cycles do not carry over as they are;
- U-mode, all of it new there.

The three are in Escapement, the checks of `sw/edf` run over the target too
(`make -C sw/edf checks`), and the Forth here runs on it. `sw/edf/Escapement.h`, a copy
of part of Escapement's API, is gone since 2026-12-25. The kernel of `sw/edf` stays, by
the maintainer's decision of 2026-12-24, as the core's test kernel, with a header of its
own: the 23.0 cycles, the early release, strict ties and most mutants are checked over
it alone.

### 11. Escapement's other schedulers on the core

Step 9 gives the core the hard kernel under EDF alone. The other schedulers follow, a
step of their own since 2026-12-22, each with a little hardware:

1. deadline-monotonic scheduling, in the unit since 2026-12-31
   ([docs/edf.md](docs/edf.md#deadline-monotonic-priorities)), and on the board since
   2027-01-01 ([docs/results.md](docs/results.md#the-deadline-monotonic-priorities));
   over Escapement's kernel, by `make -C sw/edf firm-checks` alone;
2. the soft kernel: the unit's (m,k)-firm slots, on the board since 2027-01-01
   ([docs/mk-firm.md](docs/mk-firm.md)), and Escapement's kernel on them, `FIRM=1`, on its
   main since 2027-01-02;
3. EDF*, the speed register and the release interrupt, with OTE and DM_SLACK in
   software;
4. DRA in hardware last, only for the tile or a chip.

What each needs is in [docs/ideas.md](docs/ideas.md), "All of Escapement's schedulers in
hardware".

## The order across the three projects

Escapement, this core and escapement-forth move together
([docs/ideas.md](docs/ideas.md), "The three projects together").

**Done.** Version 0.1.0, on 2026-12-18. Version 0.2.0, on 2026-12-25: Escapement's
kernel on Xh3edf with its budgets, its windows and its U-mode, the Forth over it, its
words run on an event in M-mode, the `EDFCFG` bit that clears a release, the masking
measured, and a CI that builds against the pinned versions, and against Escapement's main
too, to see drift without failing.

**Now, toward 0.3.**

- The `EDFSEL` rule and the Forth's ring by `amoadd` ([docs/ideas.md](docs/ideas.md),
  "Masking less"). Once the kernel had started, the measure found no interrupt that
  waited on a masked section, in runs where few devices interrupt, so neither presses.
- More slots, 12 rather than 8 on core 0 ([docs/ideas.md](docs/ideas.md), "More
  slots").
- The checks of this repository over the early release of Escapement's kernel, its option
  `LEAD=1` since 2026-12-27
  ([escapement#285](https://github.com/beber007/escapement/issues/285)).
- escapement-forth itself on Escapement v0.2: its Pico and web builds still pin
  v0.1.0-17 ([docs/ideas.md](docs/ideas.md), "The three projects together").
- Of Escapement's small issues, #179 is left, home's Pico 2 that stops after a reload.

**Medium term.**

- #65's words run on an event in U-mode too, which takes event-driven tasks there from
  Escapement's kernel.
- This repository's checks of deadline-monotonic scheduling over Escapement's kernel, which
  has it on Xh3edf since 2026-12-31 (step 11).
- Escapement's #23 on the Hazard3; live tasks and `wfi` in the Forth.

**Long term.**

- EDF* and the speeds; DRA in hardware (step 11).
- The Tiny Tapeout tile (step 8).

## Not planned

[docs/ideas.md](docs/ideas.md), "Set aside", gives the reasons: a DMA, Zcmp, core 1
in U-mode, core 1 watching core 0.
