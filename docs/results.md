# Results

Every figure measured on escapement-core, with its date, its platform and the way it
was taken. [verification.md](verification.md) says how correctness was checked; this
page is about cycles, cells and megahertz.

- [In short](#in-short)
- [How the figures are taken](#how-the-figures-are-taken)
- [Calibration of the bench](#calibration-of-the-bench)
- [Where the cycles go in software](#where-the-cycles-go-in-software)
- [Latency](#latency)
- [Cost](#cost)
- [Escapement's port on the simulated SoC](#escapements-port-on-the-simulated-soc)
- [On the board](#on-the-board)

## In short

Cycles from a task's arrival to its first instruction:

| Kernel and core | Where measured | Cycles |
|---|---|---:|
| Escapement, hard kernel, EDF in software, RP2350's Hazard3 core | Pico 2 | 474 |
| The same on the RP2350's Cortex-M33 core | Pico 2 | 371 |
| Escapement v0.2.0, hard kernel, EDF in software, unchanged, on the SoC | ULX3S | 460.0 |
| Escapement's kernel on Xh3edf, experimental | ULX3S | 68.0 |
| The same, with register windows | ULX3S | 39.0 |
| Xh3edf, under the test kernel | bench | 43.9 |
| Xh3edf and register windows | bench | 22.0 |
| Xh3edf and register windows | ULX3S | 23.0 |
| The same, from the tick of the arrival | bench, ULX3S | 20.0 |
| The same, released one tick early | bench, ULX3S | 8.3 |

The last two rows count from the tick of the arrival, the others from the idle loop's
last timestamp before the task. The bench (`sim/rp2350`) models the RP2350's bus and its
wait states, and the SoC has none: on the scheduler's path, the two can differ by about
a cycle.

The Pico 2's figures were measured under Escapement's hard kernel (its `docs/riscv.md`,
2026-11-06). Those of the ULX3S are of 2026-12-16 and 2026-12-25; the bench's are of
2026-12-15. The sections below give each with its method.

## How the figures are taken

**Three platforms.** Figures come from the bench, the simulated SoC, or the board.

| Platform | What it is | Wait states |
|---|---|---|
| the bench, `sim/rp2350` (`tb`, `tb-edf`, `tb-edfw`) | one core on a model of the RP2350's bus, simulated | the RP2350's: APB wait states, and contention between the core's two ports on an SRAM bank |
| the simulated SoC, `fpga/build-sim/soc_sim` | the two-core SoC of `fpga/`, simulated whole | none |
| the board | the same SoC on a ULX3S 85F | none |

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image, and on 2026-12-16 they did. The bench with contention differs from
them by about a cycle on the scheduler's path.

**Latency.** The latency is the number of cycles from a task's arrival to its first
instruction. Two images measure it, from two references:

- Escapement's `LatencyPico2.c`, built unchanged (`LatencyEDF`, `LatencyEDFW`),
  measures from the idle loop's last timestamp before the task starts.
- `sw/edf/LatencyTick.c` measures from the tick of the arrival, with `EDFTIME`,
  `EDFPHASE` and `EDFSTART`. Only this one holds with an early release, which
  interrupts the idle loop before the arrival.

Unless said otherwise, an Xh3edf figure is the mean of 90 instances, the first 10
discarded.

**Code placement moves the figures.** They shift by up to about 2.5 cycles, either
way, with where the code sits in memory: a 32-bit instruction that is not aligned on 4
bytes takes a cycle more to fetch. Changes elsewhere in the kernel move the code, and
so the figures. Before the overrun handler was added, the same images measured 42.0
and 26.9; the sources of commit f8cbd3c gave 41.5 and 24.5, with the handler's path
unchanged. The tables give the current sources as built by `make -C sw/edf`.

**Versions.** `sw/deps.mk` pins the versions of Escapement and escapement-forth.
Escapement's was its tag v0.2.0 until 2026-12-22, then a commit of its main, 933e71e,
which has its target for this core. The figures of v0.2.0 hold for it: on
2026-12-22 the images of `sw/edf`, and those of Escapement's port that v0.2.0 builds
too, on the hard and the soft kernels, were the same from both, byte for byte
(`objcopy -O binary`). From 2026-12-24 it was 47c28b0, whose images of `sw/edf` and of
the port, the target's among them, are 933e71e's, compared the same way. Since 2027-01-02
it is c75fe12e, whose images are 47c28b0's, compared the same way, where 47c28b0 builds
them too (the target's `LatencyTickPico2`, and the port's `BusyPico2` and `IdlePico2`, are
new): those of `sw/forth`, of `make -C sw/edf all fpga port target checks`, of the port's
soft kernel, and of the target with `WINDOWS=1`, with `BUDGET=1`, and with
`BUDGET=1 UMODE=1`, without the windows and with them.
`tools/fpga_run.py` prints the
three projects' commits beside a board run. Earlier figures, on Escapement v0.2.0-rc1
(e94b33b), say so.

## Calibration of the bench

The bench is one Hazard3 core configured as the RP2350's (its datasheet, table 387)
on a model of the chip's bus and of the peripherals an Escapement image touches. The
Pico 2 measured its Hazard3 cores at 150 MHz, under Escapement's hard kernel and EDF
(Escapement's `docs/riscv.md`). On 2026-12-12 the bench ran the same images, built
again at the commits measured. Means of 20 instances (the scheduling round: of 30):

| Image, Escapement's commit | Pico 2 | Bench | Without contention |
|---|---:|---:|---:|
| `LatencyPico2`, de4661f (2026-11-06) | 474 | 474.0 | 469.1 |
| the same with the counters of the round | 531 | 532.5 | 523.0 |
| its scheduling round, in those counters | 231 | 232.3 | 224.0 |
| `SuspendPico2` of 30fe275, the hard kernel of abdce7c | 307 | 305.5 | 304.0 |
| `SuspendPico2`, the hard kernel of #102, 30fe275 (2026-11-21) | 555 | 553.5 | 549.0 |

The bench comes within 1.5 cycles of the chip in each, once it models what the
datasheet says of the bus:

- an APB access takes three cycles to read and four to write (2.1.4);
- the core's instruction and data ports, two managers of one priority, take turns on
  an SRAM bank both reach at once (2.1.1);
- SRAM0-3 and SRAM4-7 are striped on the address's bits 3:2 (2.2.3).

Without that contention (`--no-contention`) the bench counted 3 to 8 cycles fewer.
`LatencyPico2` of v0.2.0-rc1 (e94b33b), which the chip has not run, counts 480.9.

## Where the cycles go in software

From an alarm of TIMER0 to the first instruction of `LatencyTask`, Escapement
v0.2.0-rc1 (e94b33b), hard kernel and EDF, on the bench (`tools/profile.py`,
2026-12-12):

| Stretch | Cycles |
|---|---:|
| the kernel's round, `_OSSoftTimerInterrupt` to `_OSSetTimer` | 268 |
| the context switch to the task | 100 |
| the timer driver: dispatch, `_OSIOHandler`, `Alarm0Handler` | 49 |
| the interrupt's return, its registers restored | 30 |
| the interrupt's entry, its registers saved | 26 |
| the soft interrupt taken, the idle loop | 5 |
| **total** | **478** |

The kernel's round is the largest stretch, 56 % of the path. The Cortex-M33 of the
same chip takes 371 cycles for the same path (Escapement's `docs/riscv.md`,
2026-11-06).

A second run of the profile, on another build of the image (its commit not recorded),
counted 475 cycles in the same proportions, in finer stretches:

| Stretch | Cycles |
|---|---:|
| `ExternalHandler` + `ExternalSaveContext` (entry, 16 registers, `mepc`, `mstatus`) | 26 |
| dispatch, `_OSIOHandler`, `Alarm0Handler` | 36 |
| back to `ExternalDispatch`, `_OSIOHandler` again, for the soft interrupt | 14 |
| `_OSSoftTimerInterrupt` | 14 |
| `_OSTimerInterruptHandler` up to `_OSSetTimer` (of which `_OSGetActualTime` 11, `_OSTimerIsOverflow` 7, LL and SC 9) | 166 |
| `_OSSetTimer` | 31 |
| the handler's tail (clear the soft interrupt, `MoreToServe`, `_OSScheduleTask`, epilogue) | 53 |
| `ExternalDone` (restore, `mret`) | 30 |
| `_OSContextSwapHandler`, `SwapCreateNewContext`, `SwapEnd` | 102 |

**What needs no change to the core.** On 2026-12-12 the bench weighed three changes
to the build alone on `LatencyPico2` of v0.2.0-rc1, the core unchanged, means of 20
instances ([ideas.md](ideas.md), ideas 17 to 19):

| Build | Cycles |
|---|---:|
| as built | 480.9 |
| with the RP2350's extensions (Zba, Zbb, Zbs, Zbkb, Zcb, Zcmp) (19) | 476.4 |
| `.data`, `.bss` and the stack guard in SRAM4-7, the code in SRAM0-3 (17) | 475.9 |
| the vector table, `Escapement_RISCV_a.o`, `Escapement_Interrupts.o` and `Escapement_Timer.o` in SRAM8 (18) | 478.2 |
| 19 and 17 together | 471.1 |
| 17 and 18 | 473.9 |
| all three | 472.1 |

Some 10 cycles, 2 %, on the chip as it is. The Pico 2 has not run these images.

## Latency

### On the bench

On `sim/rp2350` on 2026-12-15 (the first rows on 2026-12-13), 150 cycles per tick.

| Kernel and core | Bench | Cycles | Range |
|---|---|---:|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF (`LatencyPico2`, e94b33b) | `tb` | 480.9 | 477-484 |
| the same, built with the core's extensions and data in SRAM4-7 (above) | `tb` | 471.1 | 471-473 |
| Cortex-M33 of the same chip, on the Pico 2 (Escapement, 2026-11-06) | | 371 | |
| no kernel: the task is the alarm's handler (`sim/rp2350/sloth`) | `tb` | 37.7 | 36-39 |
| **Xh3edf** (`LatencyEDF`) | `tb-edf` | **43.9** | 42-45 |
| **Xh3edf and windows** (`LatencyEDFW`) | `tb-edfw` | **22.0** | 21-24 |
| **Xh3edf, windows, released a tick early** (`LatencyTickWL`) | `tb-edfw` | **8.3** | 8-9 |

`LatencyEDF` and `LatencyEDFW` measure from the idle loop's last timestamp.
`LatencyTick` measures from the tick of the arrival: 40.0 cycles without windows
(`LatencyTick`), 20.0 with (`LatencyTickW`). The early-release figure is a
`LatencyTick` one too: the handler is already waiting at the arrival tick, so the 8.3
cycles cover leaving the wait loop and calling the task.

The "no kernel" row is the Sloth floor: a task that is the handler of TIMER0's alarm,
on the stock core. Of the 32 cycles from the alarm to the task's first instruction, 24
are the entry's saves and 6 the dispatch (`sim/rp2350/sloth/sloth.S`).

Escapement's `LatencyPico2` of v0.2.0-rc1, built for its own port, still measures
480.9 on `tb-edf` and `tb-edfw`: with `MWINDOWS` off, the extended core runs
Escapement unchanged.

### On the SoC

Without wait states or contention, the SoC's figures are not the bench's. The same
sources, built for its memory (`make -C sw/edf fpga`):

| Image | Simulated SoC | Board |
|---|---:|---:|
| `LatencyEDF` | 43.0 | 43.0, every instance 43 |
| `LatencyEDFW` | 23.0 | 23.0, every instance 23 |
| `LatencyTickWL` | 8.3 | 8.3, 8 to 9 |
| Escapement's port, hard kernel, `LatencyPico2` (v0.2.0) | 460.0 | 460.0, 459 to 462 |
| Escapement's port, soft kernel, `LatencyPico2` (v0.2.0) | | 573.0, 571 to 573 |
| Escapement's target for this core, `LatencyPico2` (933e71e) | 68.0 | 68.0, 68 to 69 (47c28b0) |

The simulated figures are of 2026-12-15, the target's of 2026-12-22, the board's of
2026-12-16, and of 2026-12-25 for `LatencyEDF`, `LatencyTickWL` and the target.
`LatencyTickWL` gave 9.0 in the simulation of 2026-12-15; the image the board ran gives
8.3 there too. The SoC, simulated whole, and `tb-edfw --no-contention` agreed to the
cycle at a tick of 150.

The SoC's figure for `LatencyEDF` went from 40.0 to 43.0 when the overrun handler
moved the code, which shows how much placement matters without wait states.

For Escapement's port, the bench counts this `LatencyPico2`, linked for the SoC's 64 KiB
(`make -C sw/edf port`), at 460.9 cycles with `--no-contention --apb-waits 0 0`, that is
without its wait states, and 491.9 with them. Linked for the RP2350, as Escapement's
Makefile does by itself, it takes the 480.9 above, v0.2.0-rc1's and v0.2.0's alike: on
2026-12-22 the bench gave the pinned Escapement 480.9 linked so, and 491.8 for the SoC,
on 30 instances.

### What U-mode costs M-mode tasks

Built with `EDF_UMODE`, the handler tests `MPP` at its entry and the U bit before it
calls the task. On `tb-edfw`, 2026-12-16:

| Image | Without `EDF_UMODE` | With |
|---|---:|---:|
| `LatencyEDFW` | 22.0 | 26.0 |
| `LatencyTickW` | 20.0 | 25.0 |
| `LatencyTickWL` | 8.3 | 11.0 |

The stacks are swapped out of line, so that from M-mode no branch is taken; in line,
`LatencyEDFW` was 28.4. Built without `EDF_UMODE`, the handler is the same
instructions as before.

## Cost

### The core alone

Placed and routed on 2026-12-13 for an ECP5 LFE5U-85F, speed grade 6 (the FPGA of the
ULX3S 85F), with nextpnr-ecp5 0.11.1 from YosysHQ's OSS CAD Suite of 2026-12-12
(`tools/fmax.sh`). The core is configured as on the RP2350, except that the register
file has no reset, so it can sit in RAM. A wrapper, `sim/fmax/fmax_top.v`, feeds the
core's ports from a shift register and folds its outputs into one pin, so nothing is
optimised away and every path runs from register to register.

| Core | Max frequency, seeds 1, 2, 3 (MHz) | Logic cells | Flip-flops | Block RAMs |
|---|---|---:|---:|---:|
| Hazard3 as on the RP2350 | 20.12, 19.91, 20.67 | 12,818 | 1,872 | 0 |
| with Xh3edf, 8 slots | 15.80, 16.15, 15.65 | 21,903 | 3,336 | 0 |
| with Xh3edf and 16 windows | 16.44, 16.33, 16.31 | 22,070 | 3,352 | 2 |

- **Area.** Xh3edf adds about 9,100 logic cells and 1,500 flip-flops: about 70 %
  more cells and four fifths more flip-flops. Most of it is 8 slots of four 32-bit
  registers, three comparisons with the time per slot, and the selection's chain of 8
  deadline comparisons.
- **Frequency.** It lowers the maximum frequency by about 20 % on the mean of three seeds;
  the seeds alone vary by up to 4 %. Before the total bandwidth server it was 11 to
  12 % (17.9 MHz). The server's own paths are not the cause: with its two comparisons
  with the time taken from registers instead, the unit made 16.45, 15.71 and 15.52
  MHz, no faster. The longest paths run through the multiplier and the CSR unit's
  interrupt logic. Probably the extra logic spreads the rest of the design out.
- **The windows.** The 16 windows take two of the 208 block RAMs and little logic: 167
  cells in this run, 835 and 93 in the two before, within the noise below. With the
  register file reset, as on the RP2350, they would be 16,384 flip-flops instead,
  which is why `tb-edfw` builds without that reset.
- **The base.** About 19 MHz is slow even for the plain core: this configuration was
  written for the RP2350's silicon, not for an FPGA. A configuration suited to an FPGA
  has not been tried.
- **Room.** The largest variant uses 22,070 of the LFE5U-85F's 83,640 logic cells,
  about a quarter.

**The synthesis itself moves these figures.** Adding a wire tied to 0 to the CSR unit,
for the overrun line, took the plain core from 13,282 cells and 19.3 MHz on average to
12,818 and 20.2, with the same logic: yosys and abc depend on the order of the
netlist. A difference of a few percent between two variants is within that noise.

### Where the frequency goes

On 2026-12-14, on the unit with windows, seeds 1 and 2 (15.34 and 15.77 MHz as it
was):

- A flip-flop on the unit's interrupt lines, between the test that the best slot
  preempts and Hazard3's interrupt controller, gave 18.06 and 17.02 MHz, as much as
  the lines cut off altogether (17.71 and 16.89). That path is the comparison of the
  best deadline with that of the task on top, then the priority of 80 interrupts,
  which Hazard3 takes unregistered here (`IRQ_INPUT_BYPASS`), then the trap. The
  flip-flop would cost every preemption a cycle, and is not in.
- Beyond it nothing single stood out: taking `EDFNEXT`, `EDFSTART` or the claim out of
  the unit, on top of the flip-flop, left 16.6 to 18.4 MHz.
- 4 slots instead of 8 made no difference, and 2 slots gave 17.2 and 17.3.
- Nor did a slower multiplier, no branch predictor or the slower branch comparison
  help: Hazard3's options gave 15.3 to 16.4 MHz.

### The unit alone, by number of slots

The unit alone under yosys, `synth_ecp5` (2026-12-16):

| Slots | LUT4 | FF |
|---|---:|---:|
| 2 | 2,243 | 727 |
| 4 | 3,797 | 1,210 |
| 8 | 6,283 | 2,159 |
| 12 | 9,272 | 3,108 |
| 16 | 12,066 | 4,040 |

A slot costs about 710 LUT4 and 237 flip-flops.

The same with the deadline-monotonic priorities (`EDF_DM`), on 2027-01-01,
by the command below with `-set EDF_SLOTS`:

| Slots | LUT4 | FF |
|---|---:|---:|
| 2 | 2,649 | 793 |
| 4 | 4,027 | 1,341 |
| 8 | 6,988 | 2,419 |
| 12 | 10,324 | 3,497 |
| 16 | 13,476 | 4,557 |

A slot then costs about 770 LUT4 and 270 flip-flops.

`EDFCFG`'s bit that clears a slot's releases costs 26 LUT4 and no flip-flop with 8 slots:
6,305 against 6,279 without it, both under Yosys 0.71+243 on 2026-12-22
(`synth_ecp5 -top hazard3_edf`).

The deadline-monotonic priorities (`EDF_DM`), on 2026-12-31, the unit alone with 8 slots
(`yosys -p "read_verilog -I hazard3/hdl hazard3/hdl/hazard3_edf.v; chparam -set EDF_DM 1
hazard3_edf; synth_ecp5 -top hazard3_edf; stat"`, the OSS CAD Suite's of 2026-12-12, and
without the `chparam`), and the core with 16 windows placed and routed by
`VARIANTS="edfw edfwdm" tools/fmax.sh 1 2 3`:

| | Unit: LUT4 | Unit: FF | Core: logic cells | Core: max frequency, seeds 1, 2, 3 (MHz) |
|---|---:|---:|---:|---|
| before (693c91b) | 6,305 | 2,159 | 19,810 | 23.48, 23.82, 23.71 |
| the commit that adds it, without `EDF_DM` | 6,127 | 2,159 | 19,652 | 24.43, 23.10, 23.64 |
| the same, with `EDF_DM` | 6,988 | 2,419 | 21,413 | 21.94, 22.97, 22.88 |

With it, the unit takes 861 LUT4 and 260 flip-flops more, and the core loses 4.7 % of
its frequency on the mean of the three seeds. Without it, the frequency is the same
within the seeds' spread. The SoC with `EDF_DM` is in the table below.

The (m,k)-firm slots (`EDF_MK`), on 2027-01-01, by the same commands, with `-set EDF_MK 1`
for the unit and `VARIANTS="edfwdm edfwmk"` for the core, both with `EDF_DM`:

| | Unit: LUT4 | Unit: FF | Core: logic cells | Core: max frequency, seeds 1, 2, 3 (MHz) |
|---|---:|---:|---:|---|
| without `EDF_MK` | 6,979 | 2,419 | 20,501 | 22.27, 23.25, 23.31 |
| with it | 7,425 | 2,625 | 21,465 | 22.92, 23.52, 22.91 |

The unit takes 446 LUT4 and 206 flip-flops more. The core's frequency is the same within
the seeds' spread. The core was placed just before the unit's reads were put under
`EDF_MK`, which took 10 flip-flops from the unit without it.

### The SoC

The SoC of `fpga/`, placed and routed for the LFE5U-85F at speed grade 6. Where three
frequencies are given they are seeds 1 to 3, unless the row names them; the others are one
seed.

| The SoC with | Logic cells | Flip-flops | RAM cells | Max frequency (MHz) | Date |
|---|---:|---:|---:|---|---|
| one core, UART, I2C | 24,855 | | | 15.46 | 2026-12-14 |
| the watchdog | 26,250 (31 %) | | | 15.81 | 2026-12-14 |
| the budgets | 27,707 (33 %) | 5,263 | 102 | 15.73 | 2026-12-14 |
| TIMER0, the clocks, SIO and the GPIO, for Escapement's port | 29,021 (35 %) | 5,595 | 148 | 15.66 | 2026-12-14 |
| the second core, its ROM, the striped SRAM, the arbiter, SIO's second port, the exclusive monitor | 55,733 (66 %) | 10,287 | 164 | 14.49, 14.65, 14.91 | 2026-12-15 |
| three changes to the unit and the interrupt controller (below) | 46,019 (55 %) | | | 17.16, 16.35, 16.83 | 2026-12-15 |
| four changes to the core's stall and its PMP (below) | 46,032 | | | 20.88, 21.53, 21.73 | 2026-12-15 |
| U-mode, the bus's error, HREADY, TIMER0's half cycle | 45,980 | 9,214 | 132 | 22.96, 21.31, 21.07 | 2026-12-16 |
| the same, built for 18.75 MHz | | | | 22.29, 23.33, 22.86 | 2026-12-16 |
| the flash's QMI and the boot ROM, the SDRAM's controller, its arbiter | | | | 21.82, 21.89, 22.60 | 2026-12-17 |
| the SDRAM's cache, 4 KiB | 45,462 (54 %) | | 137 | 21.35, 21.42, 22.08 | 2026-12-17 |
| the same at speed grade 7, the board's | | | | 24.46, 23.77, 24.08 | 2026-12-17 |
| IO_BANK0's interrupts, the PWM, SPI0 | 47,738 (57 %) | 10,553 | 137 | 21.13, 21.24, 20.49 | 2026-12-17 |
| two fixes, the arbiter and the QMI (verification.md) | 47,738 (57 %) | 10,553 | 137 | 22.86, 21.74, 21.92 | 2026-12-17 |
| the console shared with the ESP32 | 48,623 (58 %) | 10,564 | 137 | 20.96, 21.79, 22.06 | 2026-12-30 |
| the deadline-monotonic priorities | 50,459 (60 %) | 11,084 | 137 | 21.01, 19.91, 21.28, 19.94 (seeds 1, 2, 4, 5) | 2026-12-31 |
| the (m,k)-firm slots | 51,609 (61 %) | 11,496 | 137 | 20.36, 20.82, 21.56, 21.21 (seeds 1, 2, 4, 5) | 2027-01-01 |

Notes on the rows:

- **One core.** The first SoC fitted an LFE5U-25F only with 48 KiB of SRAM and 90 % of
  its logic, before its I2C controllers and watchdog; with them it took 26,250 cells,
  more than the 25F's 24,288. With one core its SRAM took 64 of the 208 block RAMs,
  and the SoC 66.
- **The watchdog.** The block alone takes 327 LUT4, 67 flip-flops and 8 RAM cells. The
  thousand cells beyond the block are probably the synthesis's noise, at the edge of
  the few percent seen above. `LatencyEDFW.elf` and `LatencyTickWL.elf` give the same
  cycles on `soc_sim` with and without it.
- **The budgets.** Their four arrays of eight 24-bit counts are 768 flip-flops. The
  latency images built before the budgets gave the same cycles on the core with them.
- **The second core.** The SRAM's 16 copies take 128 of the 208 block RAMs, the
  register files 4.
- **U-mode** came with cuts: the scheduler's prescaler on 16 bits, two breakpoints a
  core, the PMP's regions 8 to 10 off. That row is at commit 24967e4.
- **The margin.** At 18.75 MHz the worst seed of the SoC as it is, 20.36 MHz, leaves 8.6 %
  of margin; it was 12 % before the deadline-monotonic priorities, and 6 % with them
  alone. The board's chip is marked for speed grade 7, faster than the grade 6 the SoC is placed for, so the
  frequencies are on the safe side.
- **The flash, the SDRAM and the pins** cost no path of their own: the critical paths
  stay in the cores, from a register file or the multiplier. The frequency moves with
  placement, 20.49 to 22.86 MHz for one logic within a day.
- **The console shared with the ESP32.** The row also has what came since the one before,
  the bit of `EDFCFG` that clears a slot's releases and the web page's leds. The SoC
  without the ESP32's line, at 4edd59b, takes 48,542 cells (CI's run 52520249607,
  2026-12-29): the line adds 81.
- **The deadline-monotonic priorities** add 1,836 cells and 520 flip-flops, for the two
  cores, the RTL of 6cfb149 built with `ESCAPEMENT_DM` by `make -C fpga`, then placed
  with each `--seed`. They add no cycle under EDF: on `soc_sim`, `LatencyEDFW
  --instances 30` still gives 23 cycles and `LatencyTickW` 20, on 2027-01-01. On seeds 1
  and 2, the only ones compared, the SoC went from 20.96 and 21.79 MHz to 21.01 and
  19.91.
- **The router.** `--router router2` was slower here: on U-mode alone, its three seeds
  still had thousands of wires overused after 100 minutes, where router1 finishes in
  under an hour, and they were stopped. router1 stays, though one of its seeds once ran
  for hours without converging too. With the ESP32's line two placements of six were
  stopped (2026-12-29): the one with no `--seed`, slower and slower, after more than an
  hour with 78,000 arcs left, for a reason not found; and seed 4, in a loop without end.
  There a 0 and a 1 for two LUT inputs take the same wire from each other, X5/Y35/F7, in
  all of the last 41,659 steps of the router's debug output. The SoC before, on seeds 2
  to 5 and with none, routed each time. With the deadline-monotonic priorities seed 3
  was stopped too (2026-12-31), its last 3 arcs rerouted for an hour without end, and
  seeds 1, 2, 4 and 5 routed. When the count of arcs left no longer falls, change the
  seed. `fpga/ulx3s/board.mk` fixes seed 2, which routes in 20 minutes on an M1.

**Three changes** took the SoC from 14.5 to about 16.8 MHz with no cycle added
(2026-12-15). The critical path read in the netlist ran from the stack through the
test that the best preempts, the priority of 80 interrupts and `MEINEXT`'s read into
the merge of a CSR write with the read, and from there into the unit's write of
`EDFREL`: a path no instruction takes, an address being `MEINEXT` or `EDFREL`, not
both.

1. The unit now merges its writes with its own read, which is the CSR unit's whenever
   it is written. yosys proves the CSR unit's registers and outputs the same before
   and after.
2. `absdl[top]` is kept in a register, which follows every write of `absdl`, so that
   the test that the best preempts no longer reads it through the stack. A bounded
   proof finds it equal for 16 cycles from reset.
3. On the FPGA only, `IRQ_IMPLEMENTED` keeps the lines the SoC has: TIMER0's 0 to 3,
   the UART's 33, the spare 46 to 51 that software forces, and the scheduler's 16. The
   others' bits of `meiea`, `meifa` and `meipra` read 0.

The flip-flop on the unit's interrupt lines, tried on top, gave 16.79, 16.87 and
16.20 MHz: nothing more, and it is not in.

**Four more** took it to about 21.4 MHz, again with no cycle added (2026-12-15). The
critical path had become Hazard3's own: the instruction decoded, the load or store's
address added, the PMP's 11 regions checked, and the result stalling the pipeline.

1. The stall now waits on whether the bus is free, not on the PMP: an access the PMP
   refuses traps once the bus is free rather than at once. `sw/edf/PmpCheck.c` checks
   such refusals, alone and behind a store to the bus.
2. On the FPGA only regions 0 to 3 are dynamic; Escapement's stack guard takes region
   0, and 4 to 7 are off for good. Eight dynamic regions cost about 10 % of the clock.
3. Regions 8 to 10, the RP2350's hardwired ones, took writes to their `pmpaddr` all
   the same, so their comparators were whole; they are read only now, as on the chip.
4. `EDFREL` takes the value written as it is, not merged with its read, the time:
   `csrrs` and `csrrc` on it now write their operand, which cuts a path through the
   unit's read. Xh3irq merges its writes with its own read too, and the other CSRs'
   merge no longer reads either unit.

yosys's equivalence check of the CSR unit against the one before did not conclude in
five hours and was stopped; the benches' images give the same cycles as before, each
one.

## Escapement's port on the simulated SoC

Escapement's RISC-V port, built by its own Makefile (`make -C sw/edf port`), on
`soc_sim`, 2026-12-15, Escapement at aeea68f, the two cores running:

| Image | What is checked | Result |
|---|---|---|
| `LatencyPico2` | from the alarm to the task, mean of 40 | 460.0 cycles |
| `IPCPico2`, 8 million cycles | the criteria of Escapement's `tools/pico2_check.py` | 1,198 and 667 records taken, none out of order; 484 slot buffer reads, none repeated nor torn; no register changed |
| `SoakPico2`, 40 million cycles | the same | 4 s, the eight parts active, no error |
| `FIFOCoresPico2`, 30 million cycles | the same | each core's 500 records taken once, their sums right, none torn nor out of order |
| `FourSlotCoresPico2`, 40 million cycles, `--tick-cycles 150` | the same | 8,544 reads, none torn nor backwards; the plain array torn 303 times |
| `ThreeSlotCoresPico2`, 40 million cycles, `--tick-cycles 150` | the same | 8,544 reads, none torn nor backwards; the plain array torn 291 times |
| `LitmusPico2`, 45 million cycles | `tools/check_litmus.py` | 53,390 rounds or more of each test, none weak, each with rounds where the cores overlapped |
| `TaskLEDPico2`, 3.5 million cycles | `tools/check_gpio.py` | passes with `--chip-mhz 150` (below) |
| `TestTimerEventPico2`, 1.6 million cycles | `tools/check_gpio.py` | passes with `--chip-mhz 150` (below) |

On 2026-12-14, with one core, `SoakPico2` ran with `--set SoakLaunchCore1 0`, which
skips its part between the cores, and gave 3 s, no error. `TaskWrapPico2` waits for
the kernel clock's wrap, 2^30 us, some 18 minutes of simulated time, and was not run
there; it ran on the board on 2026-12-25
([below](#escapements-kernel-on-xh3edf-and-the-rest-again)).

**The GPIO show the schedule right and the clock slow** (soc_sim, 2026-12-16, the
SoC at 12.5 MHz, TIMER0's microsecond 12 and 13 cycles in turn). The periods of
`TestTimerEventPico2` hold, 4,990 to 5,010 us of 5,000 and exactly 10,000; its high
times do not, at 2 %: 1,059 to 1,060 us for 1,000 and 2,058 for 2,000.
`TaskLEDPico2`'s probe, GPIO 4, jitters by 47 us, its periods 1,953 to 2,047 us of
2,000. These are the kernel's cycles, some 730 from an alarm to a pin and 580 of
preemption, which at 12.5 cycles a microsecond take 58 and 46 us, and on a Pico 2's
150 MHz 4.9 and 3.9. With `--chip-mhz 150`, which counts them so, both images pass;
without it, they fail.

**The watchdog** (`soc_sim`, 2026-12-14; a second of the test is 4,000 ticks there):

| Image | What it does | Result |
|---|---|---|
| `SoakEDFSim.elf`, 3.8 million cycles | runs, the watchdog armed | 8 seconds without error |
| `SoakEDFHang.elf`, 2.4 million cycles | a task hangs at second 3, interrupts off | not reset yet |
| `SoakEDFHang.elf`, 2.7 million cycles | the same | reset by the time out, REASON TIMER |
| `SoakEDFForce.elf` | the heartbeat writes TRIGGER at second 3 | reset at once, REASON FORCE |

In both resets SCRATCH0 held the seconds of the run.

**Escapement Forth's I2C examples.** `i2c.fs`, `sht4x.fs` and `adxl345.fs` pass in the
simulation, the last reading 0, 0 and 998 mg, the device flat. `hub.fs` serves both
sensors and the display on one bus every 10 ms. With `oled.fs` the display is written,
but a run took up to 1,011 us, and 36 of 479 went over the budget of 1 ms and were cut
(`soc_sim`, 2026-12-14, the SoC then at 12.5 MHz, twelve times slower than a Pico 2).

### Where interrupts are masked

`soc_sim --masking` ([fpga/README.md](../fpga/README.md)) on core 0, on 2026-12-22 and
23, over 1.5 million cycles, 3 million for `LatencyTickW`, 16 million for the Forth. The
start is the code before the kernel first lets the interrupts in, once. A trap is a
device's or the scheduler's interrupt, masked from its entry until its handler lets the
others in. The other sections are those of the check's own recorder, `Log`, which no
application has.

| Image, its kernel | The start | A trap, the longest | `Log`, the longest | Interrupts held back |
|---|--:|--:|--:|---|
| `CheckEDFW`, `sw/edf` with windows | 700 | 14 | 48 | none |
| `LatencyTickW`, `sw/edf` with windows | 324 | 14 | none | none |
| `CheckEDFW`, Escapement's with windows | 26,537 | 32 | 254 | one, 112 cycles, in the start |
| `CheckTBSW`, Escapement's with windows | 26,605 | 32 | 251 | one, 69 cycles, in the start |
| `CheckEDF`, Escapement's without windows | 26,528 | 61 | 286 | one, 112 cycles, in the start |
| The Forth in U-mode, Escapement's kernel, the session of `tools/check_forth.py` | 15,282 | 64; 75 for a system call | none | one, 64 cycles, in the start |

Once started, no interrupt waited on a masked section in any of these runs, and the
kernels' own sections last 75 cycles at most, those of a system call from U-mode.
`LatencyTickW` has one more of its own, `claim`, of 11 cycles. Few devices interrupt in
these runs.

The table is of `mstatus.MIE` alone. The Forth's `ForthMask` holds the external
interrupts back in `mie`, by a system call, until a second one lets them in. The same
session, run again on 2026-12-23 with a monitor that sees that too, did so 3,274 times
in its 16 million cycles: 408,770 cycles in all, 2.6 % of them, 125 each on average and
173 at most, 9.2 µs at 18.75 MHz. No external interrupt was pending meanwhile. That says
little of a busier device: one that came at the start of the longest would have waited
those 173 cycles.

## On the board

A ULX3S v3.1.8, its LFE5U-85F marked `7BG381C`, its SDRAM a W9825G6KH-6 (32 MiB) and
its flash an IS25LP128 (16 MiB), on 2026-12-16. The steps are those of
[fpga/BOARD-CHECKS.md](../fpga/BOARD-CHECKS.md).

### At 12.5 MHz

The SoC built from commit 9cbe0d3, placed and routed for speed grade 6 at 22.99 MHz,
a tick of 125 cycles, 10 us. The images of `sw/edf` were built against Escapement's
checkout at a2e4716, four commits past v0.2.0, those of its port against v0.2.0
itself (172f8e8), which `sw/deps.mk` pinned then; escapement-forth at 60d488c.

| Step | Result |
|---|---|
| 1. The bitstream | loaded into the FPGA's SRAM; the LED blinks |
| 2. The debugger | IDCODE 0x41113043, two harts, core 0 halted |
| 3. `LatencyEDFW` | **23.0 cycles**, every instance 23, as in the simulation |
| 4. `CheckEDFW`, `CheckEDFWL`, `CheckTBSWL` | pass |
| 4. `CheckOverrunW`, `CheckBudgetW` | pass; task 0 37,543 to 37,549 cycles a run |
| 5. `SoakEDFHang`, `SoakEDFForce` | reset by the watchdog (timer, force), SCRATCH0 kept |
| 5. The pause | halted 10 s, the watchdog did not fire (0x50414B53) |
| 5. `SoakEDF`, an hour | 3,601 s, no error, no overrun, the eight parts active |
| 6. Escapement Forth in U-mode | the console as `check_forth.py`'s session: 50 runs in 50 ms, `slow` cut at each run, 0.9 % load |
| 6. The pins | GPIO 25 lights led 1; the six buttons read GPIO 10 to 15 |
| 6. The faults | at the console and in a slot, each stopped there; a word stuck, cut at its budget |
| 7. I2C | not run: no sensor on J1 yet |
| 8. `PmpCheck`, `UmodeCheck`, `UpmpCheck` | pass; 6 faults; 14 traps and 0x600dcafe read back |
| 8. A step across a KEEP `mret` | to the slot's task, `dcsr` PRV 0, U-mode |
| 9. `LatencyPico2` | **460.0 cycles**, 459 to 462, as in the simulation |
| 9. `IPCPico2`, `FIFOCoresPico2`, `SoakPico2` | pass `pico2_check.py`'s criteria |
| 9. `LitmusPico2`, 20 s | 297,050 rounds of each test, none weak, each with overlaps |

### At 18.75 MHz

The same day: the SoC built from commit fbbefa7 with `SOC_KHZ=18750 TICK_US=8`, a tick
of 150 cycles, placed and routed at 22.29 to 23.33 MHz on seeds 1 to 3, and the
images built again for it. The figures in cycles did not move.

| Step | Result |
|---|---|
| 3. `LatencyEDFW` | **23.0 cycles**, every instance 23 |
| 4. `CheckEDFW`, `CheckEDFWL`, `CheckTBSWL`, `CheckOverrunW` | pass |
| 4. `CheckBudgetW` | pass; task 0 45,040 to 45,046 cycles a run, as in the simulation |
| 5. `SoakEDFHang`, `SoakEDFForce` | reset by the watchdog, SCRATCH0 kept |
| 5. `SoakEDF`, an hour | no error, no overrun, the eight parts active (see below) |
| 6. Escapement Forth in U-mode | the session passes; `tk` 20 us at most, 31 before |
| 8. `PmpCheck`, `UmodeCheck`, `UpmpCheck` | pass |
| 9. `LatencyPico2` | **460.0 cycles** |
| 9. `IPCPico2`, `FIFOCoresPico2`, `SoakPico2` | pass |
| 9. `LitmusPico2`, 20 s | 445,664 rounds of each test, none weak |
| 9. `FourSlotCoresPico2`, `ThreeSlotCoresPico2` | overrun, as at 12.5 MHz: 23 and 22 reads |
| 9. `UARTEchoPico2`, 180,000 baud | a line, the 256 byte values and 64 lines on each other's heels sent back whole |
| 9. `UARTSendersPico2`, 20 s | 31,127 lines on the port, every one whole, of 33,523 queued by the halt |

In that hour `SoakEDF` counted 4,501 of its seconds: its second was fixed at 100,000
ticks, which took 0.8 s at 8 us. `SOAK_SECOND` now follows the tick, and 60 s count
61. The Forth's words ran 1.5 times faster than at 12.5 MHz.

`FourSlotCoresPico2` and `ThreeSlotCoresPico2` read their buffer 32 times a
millisecond from a task whose deadline is the next millisecond. That wants about the
150 cycles a microsecond of a Pico 2, and no clock this ECP5 reaches gives it: the
task overruns and the kernel stops, after 14 reads at 12.5 MHz, 23 and 22 at 18.75.
In the simulation `--tick-cycles 150` runs them.

### Escapement's soft kernel

The same evening at 18.75 MHz: `make -C sw/edf port PORT_KERNEL=SOFT`, against
v0.2.0, the bitstream of the run above.

| Image | Result |
|---|---|
| `LatencyPico2` | **573.0 cycles**, 571 to 573; the hard kernel 460.0 |
| `SoakPico2`, `IPCPico2`, `FIFOCoresPico2` | pass `pico2_check.py`'s criteria |
| `SoakFirmPico2` | passes `SoakPico2`'s criteria; over 30 s its (m,k)-firm task ran 2,403 mandatory and 3,407 optional instances, dropped 196, no error, 4,117 us at worst from an arrival to the end |

### The flash, the SDRAM and the pins

On 2026-12-17, the same board at 18.75 MHz, the SoC with the QMI, the SDRAM and its
cache, and the pins' blocks, built on f6bbdce with those changes not yet committed,
placed and routed for speed grade 6 at 21.25 MHz, then again with the two fixes of
[verification.md](verification.md#the-soc) at 21.38 MHz. Every check below passed on the second, except `DeviceTask` without
windows and the watchdog's resets, run on the first only; `MemDual` ran on the second
only. Escapement Forth from its branch
far-memory, 60d488c and the arrays' placement.

| Check | Result |
|---|---|
| `LatencyEDFW` | 23.0 cycles, every instance 23: the new blocks cost the scheduler nothing |
| `MemCheck` | the flash's ID 9d6018, XIP and direct mode agree, a sector erased and programmed; 2,047 words of the SDRAM: 0 errors |
| `MemAll` | all 8,388,608 words of the SDRAM: 0 errors |
| `MemDual` | both cores on the SDRAM for 10 s: 275 passes each, 0 errors, each core reading some 140,000 of the other's words |
| Booting from the flash | `MemCheck` written at 0x400000 by `FlashWrite`, 0 errors; the bitstream loaded again, it ran alone and passed |
| With an image in the flash | `LatencyEDFW` 23.0 through `tools/fpga_run.py`; `SoakEDFHang` and `SoakEDFForce` pass, the watchdog's resets starting the debugger's image again |
| `GpioCheck`, without a finger | 13 interrupts, 0 failed, 0 of the button |
| `GpioCheck`, FIRE1 pressed in a wait of 30 s | 18 interrupts, 0 failed, 5 of the button |
| `PwmCheck` | 8 wraps, 0 failed, 6,000 cycles a period, shares of 250, 750 and 250 thousandths |
| `SpiCheck`, without the jumper | 8 frames, 0 failed, the data in high |
| `SpiCheck`, gp[6] wired to gn[6] | 8 frames, 0 failed, the bytes sent read back at 9.375 MHz |
| `DeviceTask`, `DeviceTaskW` | 20 edges, 20 instances, 0 failed; 84 and 64 cycles from the pin's write to the task, at every edge |
| The Forth, its data in the SDRAM | the console, the pins, `SAVE` kept across a reload, `UNSAVE` |
| I2C0, a Grove hub on J1 | `i2c.fs`: $3C, $44 and $53 found; `sht4x.fs` on I2C0: 20.35 C and 42.55 %, every second, 0 bad |
| The same hub, `hub.fs` and `oled.fs` on I2C0 | the SHT4x's and the ADXL345's values shown on the display |

The loop of 100,000 `DO LOOP` turns took 0.659 s with the Forth's data in the SRAM,
0.707 s in the SDRAM behind its cache, and 1.487 s in the SDRAM without the cache.

**What the board found.** The SDRAM's first controller read each word's second
halfword twice: it took each beat of a burst a cycle late, a mistake the two SDRAM
models of the simulation shared ([verification.md](verification.md#the-soc)).

### Escapement's kernel on Xh3edf, and the rest again

On 2026-12-25, the same board at 18.75 MHz. The bitstream is d71cc6f's, placed and
routed at 22.30 MHz; the images are those of 26b0644, built against Escapement 47c28b0
and escapement-forth 584c500. `sw/deps.mk` pinned the first then, and escapement-forth's
v0.3, which differs from 584c500 by its README alone.

All of it had run in the night before, the images of Escapement's target for this core
for the first time on the board, on a bitstream of 2026-12-22 from a branch that did not
have `EDFCFG`'s bit 5 yet. The cycle counts were the same; the image of that bit failed
there, and no other writes it. `TaskWrapPico2` on Xh3edf, nearly three hours, ran on that
first bitstream alone.

| Escapement's kernel on Xh3edf | Result |
|---|---|
| `LatencyPico2` | **68.0 cycles**, 68 to 69, as in the simulation; the same with `BUDGET=1` |
| with `WINDOWS=1` | **39.0 cycles**, 38 to 41; with `BUDGET=1` too, 39 at every instance; both as the same images in the simulation |
| with `BUDGET=1 UMODE=1` | 80.0 cycles, 79 to 80; with `WINDOWS=1` too, 49.0, 49 to 51 |
| `SuspendPico2` | 252 cycles at every instance; 221 with `WINDOWS=1` |
| `CheckEDF`, `CheckTBS`, `CheckTies`, `CheckOverrun`, `CheckOverrunStop`, with windows and without | pass |
| `BudgetPico2`, with user mode or not, with windows or not | passes: task 0 45,062 to 45,076 cycles over the four images |
| `UserPico2`, with windows and without | Done 1, Errors 0 |
| `WindowsPico2`, with user mode or not | 4 rounds, the deepest nesting in each, no register changed, no overflow |
| `LiveTasksPico2`, 20 s, with windows and without | 784 tasks created, 782 deleted, none late nor due after its deletion |
| `LiveTasksPico2`, an hour, with windows | 140,627 tasks created, 140,625 deleted, 1,293,756 instances of them, none late nor due after its deletion, no wrong answer |
| `IPCPico2`, `FIFOCoresPico2`, `StackGuardPico2` | pass `pico2_check.py`'s criteria |
| `TaskWrapPico2`, past its clock's 2^30 at 2 h 23 min, the tick being 8 us | the probe toggled at each of its 400 s, 21 times before and 4 after |

`pico2_check.py`'s `LiveTasksPico2` wants so many instances a second of the kernel's own
time, whose tick is 8 us here: 20 s are 2.5 of them. `SoakPico2` cannot be judged on
this target: its watchdog, 3 s of real time, resets the SoC before its second heartbeat,
8 s on, as Escapement's `docs/riscv.md` says; the image then starts again on the data
the first start left, and counts errors that are not the kernel's. `TaskWrapPico2` was
judged on its probe alone, read every 5 s here and every 2 s under the port's hard
kernel (below): the pulses of its three other tasks are too short to be seen that way.

| The rest | Result |
|---|---|
| `LatencyEDFW`, `LatencyEDF` | 23.0 and 43.0 cycles at every instance |
| `LatencyTick`, `LatencyTickW`, `LatencyTickWL` | 40, 20 and 8 to 9 cycles from the arrival's tick |
| `sw/edf`'s checks of the schedule, the overruns, the budgets and U-mode | pass |
| `EDFCFG`'s bit 5, in an image of CSR accesses after part of `sim/unit/tb_edf_clear.v`, not kept in the repository: a release waiting and one kept, left by a write of 0 and by the clear of another slot, then cleared; one kept behind an instance under way, cleared | `EDFCFG` reads as in the bench, the instance under way stays |
| `SoakEDF`, an hour | 3,601 s without error; `SoakEDFHang` and `SoakEDFForce` reset by the watchdog |
| `SoakEDF` halted 10 s by the debugger | the watchdog paused with it: the marker unchanged, and 5 s counted in the 5 s after |
| `GpioCheck` without a finger, `PwmCheck`, `SpiCheck` without the jumper, `DeviceTask`, `DeviceTaskW` | pass; 84 and 64 cycles from the pin to the task |
| `MemCheck`, `MemAll`, `MemDual` | 0 errors, every word of the SDRAM; 275 passes of each core |
| Booting from the flash, `SAVE`, `UNSAVE` | pass, the flash left blank where it was |
| Escapement's port: `LatencyPico2`, `SuspendPico2` | 460.0 and 540 cycles; the soft kernel 573.0 and 560 |
| The port's `IPCPico2`, `SoakPico2` for 30 s, `FIFOCoresPico2`, `StackGuardPico2`, both kernels | pass |
| `TaskWrapPico2`, the port's hard kernel, past its clock's 2^30 at 17 min 54 s | the probe toggled at each of its 50 s, 21 times before and 5 after |
| `LitmusPico2`, 20 s | 445,660 rounds of each test, none weak |
| `UARTEchoPico2` | 1,675 bytes sent back unchanged, no overrun |
| `UARTSendersPico2`, 10 s of the port once open | 7,038 lines of a and 8,406 of b, every one whole between the first and the last, which the capture cuts; at the full rate |
| The Forth in U-mode: its session, its trace, its faults | pass, but for the differences below |
| A step across the KEEP `mret` that launches a slot's task | stops on the task's first instruction, in U-mode; the console then answers, no overrun |
| The Forth in M-mode with its events | a word signaled each millisecond runs once in the 5 ms of its server: 4,000 times in 20 s beside three slots, no overrun; a stuck one cut at 530 us |
| The core halted 10 s, `tk 1 every` running | the unit's time stands still, no overrun |

`tools/check_forth.py` types its sessions into the board as into the simulation, and
reports an error where the board cannot do as the simulation: the greeting is sent
before the serial port is given back, nobody holds FIRE1, and in the trace the page's
clock comes before the event that says what ran before is unknown, the board running for
longer than 50 ms when it is asked. Its session of the pins (`--pins`) judges the PWM on
`soc_sim`'s log of the pins, which the board does not give, and was not judged here.
`tools/check_uart.py` compares the lines `UARTSendersPico2` queued with those on the
port, which is given back after the first ones left: only the lines were judged here.

What needs a hand was not run again: the web page, FIRE1, the jumper of SPI0. Nor was
the I2C.

### The deadline-monotonic priorities

On 2027-01-01, the same board at 18.75 MHz, its bitstream that of d63ce58, the first with
`EDF_DM`, placed and routed at 19.91 MHz. The images are those of the same commit, on the
test kernel of `sw/edf`, but for the last two rows.

| Image | Starts checked | Longest start after due, cycles | Result |
|---|---:|---:|---|
| `CheckDMW` | 1,129 | 52 | passes |
| `CheckDMWL` | 1,129 | 56 | passes |
| `CheckEDFW` | 1,192 | 49 | passes |
| `CheckTBSWL` | 1,093 | 53 | passes |
| `CheckBudgetW` | | | passes; task 0 45,040 to 45,046 cycles a run |
| `LatencyEDFW` | | | 23.0 cycles at every instance |
| `CheckDM` on Escapement's kernel | 1,128 | 260 | passes |
| `CheckDMW` on Escapement's kernel | 1,128 | 262 | passes |

`CheckDMW` on the bitstream loaded on 2026-12-30, without `EDF_DM`, starts no task, as it
should.

The last two images are not of this repository yet: `CheckEDF.c` changed to run its
deadline-monotonic set on Escapement's kernel, built against Escapement 524de89.

`CheckOverrunW`, the hour of `SoakEDF` and the other steps were not run on this bitstream.

### The (m,k)-firm slots

On 2027-01-02, the same board at 18.75 MHz, its bitstream that of the commit "Give the
SoC's cores (m,k)-firm slots", placed and routed at 20.82 MHz (seed 2): the unit has not
changed since. Seven images on the test kernel of `sw/edf`, then seven on Escapement's with
`FIRM=1`, built from its branch `xh3edf-mk`, now merged: c75fe12e, which `sw/deps.mk`
pins, gives the same images, byte for byte. Those of `sw/edf` are of
the commit that [verification.md](verification.md#the-schedule-against-edf) names. All
pass.

| Image | Mandatory | Admitted | Not run | Come during a test | Longest start after due, cycles |
|---|---:|---:|---:|---:|---:|
| `CheckMK` | 628 | 332 | 85 | 1 | 77 |
| `CheckMKW` | 628 | 332 | 85 | 1 | 64 |
| `CheckMKDMW` | 631 | 328 | 90 | 1 | 57 |
| `CheckMKQuiet` | 657 | 347 | 89 | 1 | 51 |
| `CheckMKFull` | 820 | 546 | 91 | 84 | 86 |
| `CheckMKLater` | 808 | 66 | 135 | 0 | 49 |
| `CheckMKOrder` | 939 | 427 | 69 | 5 | 51 |
| `CheckMK` on Escapement's kernel | 628 | 332 | 85 | 1 | 261 |
| `CheckMKW` on Escapement's kernel | 628 | 332 | 85 | 1 | 263 |
| `CheckMKDM` on Escapement's kernel | 631 | 328 | 91 | 1 | 139 |
| `CheckMKDMW` on Escapement's kernel | 632 | 327 | 92 | 1 | 141 |
| `CheckMKFull` on Escapement's kernel | 820 | 546 | 91 | 63 | 131 |
| `CheckMKDMLater` on Escapement's kernel | 810 | 64 | 138 | 0 | 261 |
| `CheckMKDMOrder` on Escapement's kernel | 939 | 427 | 69 | 7 | 175 |

On 2027-01-01 `CheckEDFW`, `CheckTBSWL`, `CheckDMW` and `CheckDMWL` still passed, and
`LatencyEDFW` took 23.0 cycles at every instance. Each run of the table covers some 0.6 to
2 s of the tasks, 2.4 times what the bench ran at the least.

The runs of 2027-01-01 found a fault of Escapement's kernel, which the bench had not: in
`CheckMK` a mandatory task started 203 cycles after due, for 120 allowed, no deadline
missed. The kernel chose the instance to test and counted it with the interrupts off. It
now masks them for one slot at a time, and the rows above are of the kernel corrected.

`CheckBudgetW` passed that day, task 0 taking 45,040 to 45,046 cycles a run as before, and
so did `CheckOverrunW`. `SoakEDF` was not run on this bitstream.

### Not run on the board

- Step 7, the I2C, at 12.5 MHz: no sensor was on J1 yet. It ran at 18.75 MHz on
  2026-12-17 (above).
- The logic analyser on `TaskLEDPico2` and `TestTimerEventPico2`.
- The PL011 images of the port at 12.5 MHz (120,000 baud); they ran at 18.75 MHz.
- The overrun check of `UARTEchoPico2`, which halts the core while bytes come: the
  halt takes the FT231X from the serial port.

### What the board found

Three faults, none in the core's scheduling:

- **The unit's time ran on while the debugger halted the core.** Only the budget's
  count stopped. Over a halt of 2 s `EDFTIME` took 211,375 ticks, and every halt,
  OpenOCD's examination at `init` included, overran the periodic slots once each,
  whatever its length. The time now stops with the core, as `dcsr.stoptime` says
  (commit e359a70). Since then a halt of 10 s overruns nothing, and 100 single steps
  took 368 cycles of the time.
- **OpenOCD crashed at `reset halt`**, on core 1's target, never examined.
  `fpga/ulx3s/ulx3s.cfg` now creates that target only on request (commit 639925f).
- **A step from a hardware breakpoint** stops on the same instruction until the
  breakpoint is removed (`fpga/BOARD-CHECKS.md`, step 8).
