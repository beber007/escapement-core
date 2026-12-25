# History

How escapement-core came to its first version, 0.1.0, day by day: what was built, what was
decided, what was found, and the figures that later ones replaced. The reference
pages describe the current state only; this page keeps the path.
[CHANGELOG.md](../CHANGELOG.md) lists what each version holds.

## 2026-12-12: the bench, and the ideas

- Hazard3 imported at its tag v1.0-rc1, unchanged, then the two fixes the RP2350
  carries as metal ECOs applied (upstream commits 2f6e983 and af08c0b).
- The bench: one Hazard3 core configured as the RP2350's, on a model of the chip's
  bus. Calibrated on five measurements of a Pico 2, within 1.5 cycles of each
  ([results.md](results.md#calibration-of-the-bench)).
- A profile of Escapement's path from an alarm to a task: 478 cycles, 268 of them the
  kernel's scheduling round.
- 41 ideas gathered of what a core could change for Escapement
  ([ideas.md](ideas.md)), and the three that need no change to the core weighed on
  the bench: some 10 cycles of 481.
- Six ideas that go further written down ([beyond.md](beyond.md)), among them the one
  the project then followed: tasks as deadline-ordered interrupts.
- **Decided:** the project had started with the rule that the kernel stays as it is.
  On reading the six ideas the rule was lifted: neither the core nor the kernel is
  held back.
- The "Sloth floor" measured: a task that is the alarm's handler, with no kernel, on
  the stock core, takes 37.7 cycles. The guess had been 60 to 70.

## 2026-12-13: the scheduler in the core

- Xh3edf and the register windows built, with a kernel, `sw/edf`, that builds
  Escapement's `LatencyPico2.c` unchanged.
- With windows forced on from reset, Escapement's own port reported latencies of
  millions of cycles: its context switch reads the interrupted task's registers from
  inside a handler. `MWINDOWS` is therefore off at reset.
- `tools/check_edf.py` and `tools/edf_mutants.sh` written. The first checker let the
  mutant `latest` through, and `tie` too ([verification.md](verification.md#what-the-checks-missed-at-first)).
- Two reviews of the unit and the kernel found eight bugs, all fixed, and a hole in
  the checker, which now works to the cycle. The sources of that commit (f8cbd3c)
  measured 41.5 cycles, and 24.5 with windows; before the overrun handler was added,
  the same images measured 42.0 and 26.9.
- Early release built.
- The core placed and routed alone on an ECP5: Xh3edf cost 11 to 12 % of the maximum
  frequency then (17.9 MHz).
- A first SoC, for a Colorlight i9, then moved the same day to a ULX3S 85F: on an
  LFE5U-25F it fitted only with 48 KiB of SRAM and 90 % of the logic. With one core,
  placed and routed on the 85F, it reached 15.5 MHz and used 29 % of the logic cells
  and 66 of the 208 block RAMs, 64 of them for its SRAM.
- Overruns handled as Escapement handles them. The overrun handler moved the code,
  and the figures with it: the SoC's `LatencyEDF` went from 40.0 to 43.0.
- Event-driven tasks under a total bandwidth server, and the kept release. With the
  server the unit's cost in frequency rose to 20 %.
- A UART, Escapement Forth on the SoC, and two I2C controllers with the RP2350's
  registers, so that the Forth's I2C examples run unchanged.
- Ties did not preempt at first, the strict rule.

## 2026-12-14: budgets, the watchdog, Escapement's port

- Equal deadlines preempt by default, as in Escapement, which had tried the strict
  rule and dropped it.
- The board's images run at a tick of 125 cycles, 10 us at the SoC's 12.5 MHz.
- The RP2350's watchdog, and an endurance test for it, `SoakEDF`.
- Budgets: a count of cycles per task, in the unit. Six mutants for them. The latency
  images built before the budgets gave the same cycles on the core with them, 41.0
  and 40.5.
- Escapement's own RP2350 port runs on the SoC, on one core: TIMER0, the clocks' set
  up, SIO and the GPIO added.
- Where the unit's cost in frequency goes, measured
  ([results.md](results.md#where-the-frequency-goes)).
- `hub.fs`, which served its bus every millisecond on an RP2350, was cut at every run
  on the SoC; since escapement-forth's pull request #64 it runs every 10 ms on every
  chip.

## 2026-12-15: two cores, and the clock

- The second core, its ROM, a striped SRAM with four ports, an arbiter in front of
  the peripherals. Escapement's port runs on both cores.
- `FIFOCoresPico2` lost records: the SoC had no global exclusive monitor, and every
  `sc.w` held. `soc_monitor.v` added.
- The SoC raised from 14.5 MHz to about 16.8, then to about 21.4, with no cycle added
  ([results.md](results.md#the-soc)).
- The UART made an RP2350 PL011, for Escapement's UART driver.
- With windows, the handler keeps the trap's CSRs in `s0` to `s2` rather than on the
  stack: eight instructions fewer each time. `LatencyEDFW` went from 26.9 to 22.0 on
  the bench and `LatencyTickW` from 24.3 to 20.0; on the SoC, from 24.4 to 23.0.
  `LatencyTickWL` went the other way, from 7.5 to 8.3 on the bench and from 7.0 to 9.0
  on the SoC: its path runs none of those instructions, and the wait loop, three
  instructions, now meets the tick at another phase.
- U-mode designed, and the design reviewed. The design's estimates, which the build
  replaced: 29,248 bytes of `.bss` for the Forth's data, 29.2 KB of the high half's
  32, leaving 3.5 KB for the U-mode stack where the console and the slots' words had
  about 14 KB; some 10.7 KB to spare in the low half. As built, the code space gave
  up 2 KiB for a U-mode stack of 4 KiB ([umode.md](umode.md)).

## 2026-12-16: U-mode, and the board

- U-mode built in four steps: the core, the PMP, the kernel, the Forth
  ([umode.md](umode.md)). `UpmpCheck` found the RP2350's erratum E6 in the PMP, which
  the core keeps. The Forth runs in U-mode by default.
- A peripheral address that nothing answers now faults.
- The SoC's clock set in one place, `fpga/clock.mk`. The versions of Escapement and
  escapement-forth pinned in `sw/deps.mk`.
- GPIO_IN reads the board's buttons.
- **The board.** A ULX3S 85F ran the SoC for the first time, at 12.5 MHz.
  `LatencyEDFW` gave 23.0 cycles, every instance 23, the simulation's figure: the
  first figure measured on hardware. Every check passed except the I2C, not run
  ([results.md](results.md#on-the-board)).
- **Found on the board:** the unit's time ran on while the debugger halted the core.
  Over a halt of 2 s `EDFTIME` took 211,375 ticks, and each halt overran four slots.
  The time now stops with the core. Also an OpenOCD crash at `reset halt`, worked
  around, and the FT231X's bit-bang mode, which `openFPGALoader --detect` undoes.
- Before the clock was raised, the SoC's three seeds reached 22.96, 21.31 and 21.07
  MHz: 69 % above 12.5 MHz at the least.
- **18.75 MHz.** The clock raised from 12.5 MHz, with a tick of 150 cycles, 8 us, as
  on the RP2350. The first simulation at that clock found TIMER0's microsecond 18
  cycles long instead of 18.75. On the board every check passed again, the figures in
  cycles unchanged.
- Escapement's soft kernel run on the board, on its own port: 573.0 cycles.
- **Decided:** a Tiny Tapeout tile for the unit alone, after 0.1; all of Escapement on
  the core's scheduler, through a target in Escapement itself; the SoC's 8 slots
  shared as 4 for the Forth's periods, 3 for events and 1 for a live task.

## 2026-12-17

- The mutants `tie` and `strict` repaired after a rename in the unit had left their
  expressions matching nothing, which the script reports as an error.
- Comments brought to 18.75 MHz, and the UART's results on the board recorded.
- The documentation rewritten for publication.
- **Booting from the flash.** The QMI's XIP and direct mode, a boot ROM for both cores
  that copies an image from the flash, and `FlashWrite` to write one from the SoC
  itself. The board booted `MemCheck` alone. Escapement Forth's `SAVE` keeps its
  dictionary in the flash's last 128 KiB.
- **The SDRAM.** Its first controller read each word's second halfword twice: it
  took each beat of a burst a cycle late. Both SDRAM models of the simulation had
  made the same mistake, so only the board could show it. Fixed, all 32 MiB read back
  without error.
- **A cache of 4 KiB** in front of the SDRAM. The Forth's data moved there at the
  Pico's sizes, 1,024 words and 64 KiB of code: a loop that took 2.26 times its time
  in the SRAM without the cache takes 1.07 times with it.
- **The pins:** IO_BANK0's interrupts, the PWM and SPI0, and `EDF_DEVICES`, a pin's
  edge that releases a task of the kernel, 64 cycles from the pin to the task with
  windows.
- A review of the day's code found no serious fault, and two small ones no bench
  reached: a transfer lost in the arbiter after a reset of the cores, and CS left low
  after the XIP's read when the other core had asserted it. Both fixed, each with a
  test that fails without the fix.
- The SoC with all of it: 47,738 logic cells, 21.74 to 22.86 MHz at speed grade 6, the
  latency still 23.0 cycles.
