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
| 1 | The board: the simulation's figures on a ULX3S | done, except the I2C check |
| 2 | A faster clock, set in one place: 18.75 MHz | done |
| 3 | Version 0.1, with the board's results | this version |
| 4 | Starting from the flash | next |
| 5 | The board's SDRAM | next |
| 6 | Inputs and more peripherals | begun |
| 7 | The console over Bluetooth | planned |
| 8 | A Tiny Tapeout tile | planned |
| 9 | All of Escapement on the core's scheduler | planned |

The step numbers are those the code's comments and the commit messages use.

## The steps to come

### 4. Starting from the flash

A SPI controller, so that the board boots alone; then the Forth's `SAVE` on the same
controller. Today an image is loaded by OpenOCD and is lost at power-off.

### 5. The board's SDRAM

The board's SDRAM (32 MiB, 64 on some revisions) is unused today. It would sit behind
a controller of its own and be seen where the RP2350 puts its optional PSRAM, at
0x11000000, so that the SoC stays the chip's. Too slow for the kernel's code, it would
hold the Forth's dictionary and data under a PMP region, and lift the limit of 64 KiB:
the Forth in U-mode has 1.6 KiB to spare in its half of the SRAM until then.

### 6. Inputs and more peripherals

Done: GPIO_IN reads the board's buttons, GPIO 10 to 15, and the pins driven; the
Forth's `output`, `high`, `low`, `toggle` and `pins` reach SIO in U-mode through a
system call. To come: an interrupt on an edge, SPI for devices, and PWM.

### 7. The console over Bluetooth

As the Pico W's. The ULX3S's radio is an ESP32, wired to the FPGA by a serial line
(`wifi_rxd` on K3, `wifi_txd` on K4). `top.v` would send the console to both the FTDI
and the ESP32, the SoC unchanged. A small firmware on the ESP32 would offer the Pico
W's Nordic UART service, the UUIDs that `web/view.js` of escapement-forth asks for,
and pass the bytes both ways. The page's console would work as it is; its timeline
needs the trace's events (`0x1C`), which the SoC's Forth does not send yet.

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

Today the SoC runs Escapement two ways
([docs/architecture.md](docs/architecture.md#two-ways-to-run-escapement)). Its own
RISC-V port runs the hard kernel whole, FIFOs and synchronous tasks included, but
schedules in software. And `sw/edf/Escapement.h` rewrites the part of the API that
periodic tasks use, over Xh3edf; it was taken from v0.2.0-rc1 and does not follow
Escapement as it changes.

The plan:

1. The soft kernel on the SoC, as the software reference. Done: it runs on the board,
   573.0 cycles from the arrival to the task where the hard kernel takes 460.0.
2. A target for this core in Escapement itself, which keeps Escapement's API whole and
   gives only the scheduling to the core. Periodic tasks go to the slots, as now.
   Synchronous tasks and their events go to the unit's event-driven tasks.
   `OSCreateTaskLive` and `OSDeleteTaskLive` fill or empty a slot while it runs. The
   FIFOs, buffers and `OSMalloc` stay as they are. Budgets, U-mode and the windows
   come as extensions. The Pico 2's examples would then all run on the hardware EDF,
   against their latencies in software.
3. `sw/edf/Escapement.h` removed from here, once that target passes its tests.
4. The other schedulers, each with a little hardware: deadline-monotonic, then the
   soft kernel's level bit and (m,k) accumulator, then EDF*, the speed register and
   the release interrupt, with OTE and DM_SLACK in software; DRA in hardware last,
   only for the tile or a chip ([docs/ideas.md](docs/ideas.md), "All of Escapement's
   schedulers in hardware").

The work is in Escapement's repository, on a branch, through its pull requests.

## The order across the three projects

Escapement, this core and escapement-forth move together
([docs/ideas.md](docs/ideas.md), "The three projects together").

**Now.** Booting from the flash (step 4) and the SDRAM (step 5), on the SoC.

**Soon after 0.1.**

- The masking measured, then the `EDFSEL` rule and the Forth's ring by `amoadd`
  ([docs/ideas.md](docs/ideas.md), "Masking less").
- The Forth on Escapement v0.2.
- escapement-forth#65, event-driven tasks in the Forth, on the SoC then the web,
  through a platform interface of the Forth that hides which API is below.
- The target for the hard kernel under EDF (step 9).
- The `EDFCFG` bit that clears a release ([docs/ideas.md](docs/ideas.md), "Deleting a
  task").
- More slots, 12 rather than 8 on core 0 ([docs/ideas.md](docs/ideas.md), "More
  slots").
- Escapement's small issues (#202, #195, #194, #179) fit in between.
- A CI that builds against the pinned versions, and against Escapement's main too, to
  see drift without failing.
- Then version 0.2 of this core.

**Medium term.**

- The Forth here on the target, then `sw/edf/Escapement.h` removed.
- #65 on the Pico and the timeline's rows for events.
- The console over Bluetooth (step 7).
- Deadline-monotonic scheduling, then the soft kernel in hardware.
- Escapement's #23 on the Hazard3; live tasks and `wfi` in the Forth.

**Long term.**

- EDF* and the speeds; DRA in hardware.
- The Tiny Tapeout tile (step 8).
- SPI and PWM.

## Not planned

[docs/ideas.md](docs/ideas.md), "Set aside", gives the reasons: a DMA, Zcmp, core 1
in U-mode, core 1 watching core 0.
