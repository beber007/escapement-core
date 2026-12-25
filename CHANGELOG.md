# Changelog

What each version of escapement-core holds. [docs/history.md](docs/history.md) tells
how it got there, and [ROADMAP.md](ROADMAP.md) what comes next.

## 0.2.0, 2026-12-25

Escapement's own kernel runs on the core's scheduler, and Escapement Forth over it.

### The core

- Bit 5 of `EDFCFG`, written 1, clears a slot's waiting and kept releases, so
  that an event-driven task can be deleted with none left to come. No kernel uses it yet
  ([docs/xh3edf.md](docs/xh3edf.md#edfcfg-0xbc7)).

### Software

- `make -C sw/edf target` builds Escapement's kernel for this core, `KERNEL=XH3EDF`,
  still experimental: the hard kernel's API under EDF, with budgets of cycles, the
  register windows and tasks in user mode as options. `sw/deps.mk` pins the Escapement
  that has it ([sw/edf/README.md](sw/edf/README.md#escapements-own-port), #4).
- `sw/forth` runs over that kernel, its tasks and its console in user mode, and no
  longer over `sw/edf` ([sw/forth/README.md](sw/forth/README.md)). Its build now needs a
  checkout of Escapement too, at the commit `sw/deps.mk` pins, as Escapement v0.2.0 does
  not have this kernel, and a tick of 150 cycles: at 12.5 MHz, `TICK_US=12`, not 10
  ([fpga/README.md](fpga/README.md#the-clock)). The words `SAVE` kept in the flash under
  0.1.0 are not loaded: a store is its own build's alone.
- `make -C sw/forth machine MEXTRA=-DFORTH_EVENTS` gives the Forth `EVENT`, `SIGNAL` and
  `AFTER`, words run on an event, in M-mode alone
  ([sw/forth/README.md](sw/forth/README.md#how-it-runs)).
- escapement-forth's web page shows the SoC's Forth over USB: the console answers its
  requests for the pins, the slots and the trace
  ([sw/forth/README.md](sw/forth/README.md#how-it-runs)). GPIO 15 and 20, which its tour
  drives, light leds 5 and 6 of the ULX3S.
- The kernel has 56 KiB of the SRAM: the U-mode region is its last 8 KiB, or 32 with
  `SDRAM=words` or `far` ([docs/umode.md](docs/umode.md)).
- `sw/edf/Escapement.h`, a copy of part of Escapement's API, is gone: the kernel of
  `sw/edf` stays as the core's test kernel, and its header is `sw/edf/kernel.h`. An
  application takes Escapement's kernel on Xh3edf
  ([sw/edf/README.md](sw/edf/README.md)).

### Simulation and tools

- A CI: `tools/sim_check.sh` and the bitstream on each push to `main` or `integration`
  and each pull request, the mutants each Monday, a build against Escapement's and
  escapement-forth's `main`
  ([docs/verification.md](docs/verification.md#the-layers)).
- `make -C sw/edf checks` runs the checks of the schedule and of the overruns over
  Escapement's kernel on Xh3edf too, and `tools/sim_check.sh` runs six of the ten
  ([sw/edf/README.md](sw/edf/README.md#escapements-own-port)).
- `tools/check_edf.py` checks the schedule to the end of the run, no longer to the last
  event logged: a kernel that stopped early passed, #11
  ([docs/verification.md](docs/verification.md#what-the-checks-missed-at-first)).
- `tools/edf_mutants.sh` injects 31 faults, 3 of them in the clear of `EDFCFG`.
- `tools/xh3edf_replay.sh` replays Escapement's scripts of its model of the unit on
  `hazard3_edf.v`
  ([docs/verification.md](docs/verification.md#escapements-model-of-the-unit)).
- `soc_sim --masking` tells where the interrupts are masked, for how long, and how long
  one was held back meanwhile, by `mstatus.MIE` or by its bit of `mie`
  ([fpga/README.md](fpga/README.md#the-simulated-soc)).
- `soc_sim --no-stop` runs to `--cycles` whatever `Results` holds, for Escapement's
  examples, whose `Results` is no marker ([fpga/README.md](fpga/README.md), #2).
- `make -C fpga` and `make -C fpga sim` work under GNU make 4, Linux's, where yosys's
  scripts broke.
- `tools/check_forth.py` takes `--events` and `--trace`, `tools/check_budget.py` takes
  `--chained`, and `tools/check_target.py` compares the unit that Escapement's target is
  written for with this core's.

### Measured

- On the board, Escapement's kernel on Xh3edf takes 68.0 cycles from a task's arrival to
  its first instruction, 39.0 with the windows, where its port that schedules in software
  takes 460.0; the test kernel's 23.0 have not changed
  ([docs/results.md](docs/results.md#escapements-kernel-on-xh3edf-and-the-rest-again)).
- Every board check passed again at 18.75 MHz on 2026-12-25, but the I2C and what needs
  a hand on the board, not run again, and the Forth's session of the pins, which the
  board cannot judge. An hour of tasks created and deleted on Escapement's kernel on
  Xh3edf passed too.

### Known limits

- Escapement's kernel on Xh3edf is experimental. It schedules under EDF alone, eight
  slots for the periodic and event-driven tasks together, and has no early release. Its
  tasks in user mode are periodic ones alone. Its longest run judged on the tasks'
  instances is an hour. It has neither the hard kernel's measure of execution times nor
  its trace; Escapement's `docs/api.md`, "On escapement-core's Hazard3", lists the other
  differences.
- The words run on an event are an option of the Forth's M-mode build alone.
- What is not verified is in
  [docs/verification.md](docs/verification.md#not-verified).

## 0.1.0, 2026-12-18

The first version: the scheduler in the core, checked in simulation and run on a
board.

### The core

- Hazard3 at v1.0-rc1 with the two fixes the RP2350 carries as metal ECOs.
- **Xh3edf**, an earliest-deadline-first scheduler unit: up to 16 slots (8 configured),
  periodic tasks released by the unit, event-driven tasks under a total bandwidth
  server, overruns, a stack of running tasks up to 16 deep (13 with 16 register
  windows), and a choice of tie rule ([docs/edf.md](docs/edf.md),
  [docs/xh3edf.md](docs/xh3edf.md)).
- **Register windows**: up to 16, switched on trap entry and `mret`, with `MWINDOWS`.
- **Early release** of periodic tasks, `EDFLEAD`.
- **Budgets**: a count of cycles per task, with an interrupt on the first cycle past
  the budget, and the longest instance recorded.
- **U-mode support**: `MWINDOWS.KEEP`, an `ecall` from U-mode that moves no window, a
  window overflow bit, and the scheduler's time readable from U-mode
  ([docs/umode.md](docs/umode.md)).
- The scheduler's time and counts stop while a debugger halts the core.
- For the FPGA: only the interrupt lines that exist, the load and store stall freed
  from the PMP's check, hardwired PMP regions read only.

### Software

- `sw/edf`: a kernel over Xh3edf with the part of Escapement's API that periodic
  tasks of the hard kernel use, plus event-driven tasks, budgets, and tasks in U-mode
  with faults contained and system calls.
- `sw/forth`: Escapement Forth on the SoC, its words in U-mode behind the PMP, its
  data in the SDRAM at the Pico's sizes, `SAVE` into the flash, and a saved `boot`
  word run at a cold start.
- Test images for the schedule, overruns, budgets, ties, the server, U-mode, the PMP,
  the UART, the I2C and the watchdog.

### Simulation and tools

- `sim/rp2350`: a bench of one core on a model of the RP2350's bus, calibrated to
  within 1.5 cycles of a Pico 2.
- `tools/check_edf.py`, which replays a schedule against EDF to the cycle, and the
  checkers of overruns, budgets, U-mode, the Forth, the UART, the GPIO, the litmus
  tests and the endurance test.
- `tools/edf_mutants.sh`: 28 faults injected into the unit and the windows.
- `tools/fmax.sh`: the core placed and routed alone on an ECP5.

### The SoC

- `fpga/`: two cores, 64 KiB of SRAM with four ports, a global exclusive monitor, and
  peripherals at the RP2350's addresses with its registers: a PL011 UART, two I2C
  controllers, TIMER0, SIO with the GPIO and the FIFOs between the cores, the
  watchdog, IO_BANK0 with the pins' interrupts, the PWM and SPI0. Escapement's own
  RP2350 port runs on it unchanged, on both cores.
- **Booting from the flash**: the boot ROM copies an image from the board's flash into
  the SRAM and runs it; the QMI's direct mode writes the flash; `tools/mkflash.py` and
  `FlashWrite` make and write the image.
- **The SDRAM**: the board's 32 MiB at 0x11000000, behind a 4 KiB cache.
- `soc_sim`, the SoC simulated whole; benches of its blocks.
- A ULX3S 85F board at 18.75 MHz, with a tick of 150 cycles.
- `tools/fpga_run.py`, which runs an image on the board, and
  [fpga/BOARD-CHECKS.md](fpga/BOARD-CHECKS.md), the procedure that checks a board.

### Measured

- 22.0 cycles from a task's arrival to its first instruction on the bench, 23.0 on the
  board, 8.3 when released a tick early; 480.9 for Escapement's hard kernel in
  software on the same bench ([docs/results.md](docs/results.md)).
- Every board check passed at 12.5 MHz and at 18.75 MHz; the I2C's at 18.75 MHz, with
  a Grove hub's SHT4x on 2026-12-17. The same day, booted from the flash, the board
  ran Escapement Forth's hub example from power-on: the SHT4x's and the ADXL345's
  values on the hub's display.

### Known limits

- The kernel of `sw/edf` does not implement the (m,k)-firm and power-aware kernels,
  deadline-monotonic scheduling, Escapement's event descriptors, live tasks, the
  second core, or the FIFO queues and buffers.
