# Ideas

What this core could change for Escapement, gathered on 2026-12-12 before any is chosen.
None is designed yet; each is to be weighed on the bench (`sim/rp2350`) against the
profile below before it is built.

## Where the cycles go

From an alarm of TIMER0 to the first instruction of `LatencyTask`, Escapement's
v0.2.0-rc1 (e94b33b), hard kernel and EDF, on the bench, `tools/profile.py`, 2026-12-12:

| Stretch | Cycles |
|---|---:|
| the kernel's round, `_OSSoftTimerInterrupt` to `_OSSetTimer` | 268 |
| the context switch to the task | 100 |
| the timer driver: dispatch, `_OSIOHandler`, `Alarm0Handler` | 49 |
| the interrupt's return, its registers restored | 30 |
| the interrupt's entry, its registers saved | 26 |
| the soft interrupt taken, the idle loop | 5 |
| **total** | **478** |

The Cortex-M33 of the same chip takes 371 for the same path (Escapement's
`docs/riscv.md`, 2026-11-06).

## Entering and leaving interrupts

1. **Hardware stacking, as on the Cortex-M.** On entry the core stores ra, t0-t6, a0-a7,
   `mepc` and `mstatus` itself; `mret` restores them. Alone it gains little: some 18
   stores at one word a cycle, against 26 cycles in software now.
2. **Tail-chaining**, with 1. A pending interrupt taken on `mret` skips the restore and
   the store that follows. The profile has this very case: the timer's interrupt
   restores its registers, then the soft interrupt's handler saves them again.
   Some 40 to 50 cycles, a guess. Between external interrupts the port already does
   it: `ExternalDone` takes the next one from `meinext` without leaving, and the
   kernel's soft timer interrupt, an external one, rides on that. The machine software
   interrupt of the context switch is the one taken after an `mret`.
3. **Late arrival**, with 1: an interrupt of higher priority arriving while the frame is
   stored takes the frame over.
4. **Stacking in parallel with the fetch** of the vector and of the handler's first
   instructions: the core has separate instruction and data ports.
5. **A register file per preemption level** (Xh3irq has 16 levels): taking an interrupt
   switches banks and stores nothing. Some 80 to 120 cycles, at the cost of area.
6. **Dirty registers**: a bit per register written since the last save, so a save stores
   only those; or a save engine that drains them to memory in the background, on cycles
   the data port leaves free.
7. **A vector per interrupt, straight to its driver** (as RISC-V's CLIC): no
   `ExternalDispatch` nor `_OSIOHandler` in between. Part of the driver's 49 cycles.
8. **The alarm acknowledged by the hardware** on entry, so the driver writes no APB
   register (each write costs 4 cycles).

## The scheduler in hardware

The kernel's round is the largest stretch, 56 % of the path.

9. **A ready queue in hardware**: a priority queue ordered by deadline, comparing
   deadlines across the wrap of the time (`TIME_MASK`), insertion and removal of the
   head in a few cycles, read and written as a peripheral of the core or as custom
   instructions.
10. **An arrival queue in hardware**: it compares the next arrivals with the time, moves
    arrived tasks into the ready queue itself and arms its own alarm. The round shrinks
    to reading the head of the ready queue.
11. **The preemption decided in hardware**: a comparator of the arriving deadline with
    the running task's raises the context switch directly.
12. **A whole scheduler in hardware** (as the HW-RTOS of Renesas' R-IN32, or nMPRA in the
    literature): at an arrival the hardware chooses the task and, with 5, switches to it.
    The kernel keeps the admission, the API and the configuration. The latency would
    fall to tens of cycles.
13. **A deadline register per running task** and an interrupt on a deadline missed:
    overrun detection for free.

## Time

14. **A local time base of 64 bits**, read in a cycle, in place of TIMER0's TIMERAWL over
    the APB (3 cycles a read) and of the 2^30 wrap that `_OSTimerIsOverflow`,
    `_OSGetActualTime` and `Alarm1Handler` handle.
15. **The alarm's comparator inside the core**, so arming it costs no APB write.
16. **An instruction "wait until time T"**: the idle task sleeps until the next arrival
    with nothing to arm.

## Memory and pipeline

17. **The kernel's data and stacks in another SRAM bank than its code**, so the two ports
    never collide. The contention costs 5 to 8 cycles on this path (the bench without
    it, `--no-contention`). A link script could do part of it on the RP2350 as it is.
18. **The handlers' code in SRAM8 or SRAM9**, whole banks of their own.
19. **The RP2350's extensions in the build** (Zba, Zbb, Zbs, Zbkb, Zcb, Zcmp): Escapement
    builds RV32IMAC. Zcmp's `cm.push`/`cm.pop` store and load ra and s0-s11 in one
    instruction. On the chip as it is.
20. **A data port of 64 bits**: two registers a cycle for every save and restore.
21. **Custom instructions for the kernel's hot operations**: the comparison of two
    deadlines across the wrap, a step of the sorted insertion, a lock-free enqueue.
22. **The interrupt path held in a small local memory or a locked fetch buffer**, so its
    first instructions arrive with no wait.
23. **A branch predictor tuned on the kernel's paths**, or larger.

On 2026-12-12 the bench weighed 17 to 19 on `LatencyPico2` of v0.2.0-rc1 (e94b33b),
the core unchanged, means of 20 instances: 480.9 cycles as built; 476.4 with the
extensions of 19; 475.9 with `.data`, `.bss` and the stack guard in SRAM4-7, the code in
SRAM0-3 (17); 478.2 with the vector table, `Escapement_RISCV_a.o`,
`Escapement_Interrupts.o` and `Escapement_Timer.o` in SRAM8 (18); 471.1 with 19 and 17
together; 473.9 with 17 and 18; 472.1 with all three. Some 10 cycles, 2 %, on the chip
as it is; the Pico 2 has not run these images.

## Lock-free mechanisms

24. **A reservation the kernel can rely on**: what an LR/SC pair guarantees across an
    interrupt said and kept by the core, so the kernel's retries are bounded.
25. **A double-word compare-and-swap**, which would simplify the queues.
26. **The FIFO queues, the 3-slot and the 4-slot buffers in hardware**, as SIO's FIFOs:
    a write or a read in a cycle, between tasks and between cores.
27. **A small hardware transactional memory** for the few critical sections left.

## Energy (the power-aware kernel)

28. **The change of speed in hardware**: a speed per task in its TCB, applied by the core
    at the context switch.
29. **Execution time and slack counted in hardware**, which DRA, DR_OTE and OTE compute
    in software.
30. **A sleep until the next arrival**, its clocks gated and its wake-up exact.

## Observing and protecting

31. **A trace of the scheduler's events** in hardware, timestamped into a ring buffer,
    read without stopping the core. The unit already knows the task that runs
    (`EDFRUN`), so it could feed Escapement Forth's timeline with no instruction in
    the tasks, and show the kernel and the idle time too. Not for the cost: on a Pico 2,
    `TraceNote` takes 0.76 us an instance, 0.08 % of core 0 on the 1 ms task, which is
    why the same idea for the Pico 2 was dropped (escapement-forth#58, 2026-12-02).
32. **An execution-time counter per task**, with a budget and an interrupt when it runs
    out: `ChargeRunning` and `EndRunning` in hardware, and the WCET measured for free.
33. **The PMP reloaded at each context switch** from the TCB: a stack guard per task.
34. **The (m,k)-firm counters of the soft kernel** in hardware.

## Further out

35. **One hardware thread per task** (a barrel processor, as XMOS's xCORE): 8 or 16
    contexts, the one with the nearest deadline issuing. No context switch at all.
36. **A kernel core**: a second, small core or a microcoded engine runs the scheduler
    alongside, and the core of the tasks never runs kernel code.
37. **Global EDF over both cores in hardware**, the ready queue shared.
38. **A precision-timed core** (the PRET machines): every path of constant length, the
    latency the same at each instance, its bound computed rather than measured.
39. **A bound proved**: the core and the kernel's path modelled together, and a proof
    that an alarm reaches its task within N cycles.
40. **The task set itself compiled into hardware** by high-level synthesis, for a system
    whose tasks never change.
41. **Clockless logic** for the idle task and the wake-up.

## Masking less (reviewed 2026-12-16)

Interrupts are masked today in two places. The kernel masks around each access to a
slot (`EDFSEL`, then the slot's registers, `sw/edf/edf.c`), because a task that
preempts could change `EDFSEL` in between. Applications mask around shared data, as
the Forth does for the ring its slots print into (`ForthMask`), through a system call
in U-mode. A review of what could replace this, read from the code, nothing yet
simulated:

- **Measure first.** The sections around `EDFSEL` are 5 to 8 instructions. The longest
  are probably elsewhere: the handler's entry until it unmasks, the overrun handler
  with its hooks, the Forth's `Measure`. A monitor in `soc_sim` would count the cycles
  where an interrupt is pending and not taken, by the PC where the masking began, under
  `CheckEDFW`, `LatencyTickW` and the U-mode Forth running `hub.fs`.
- **`EDFSEL` without masking, with no hardware.** Stacking `EDFSEL` with the running
  tasks would not be enough: the overrun hook is not a task, and `OSGetTaskCycles`
  writes `EDFSEL`. Since tasks and hooks nest and run to completion, a rule is enough:
  each function does `old = csrrw EDFSEL, slot`, its accesses, then `csrw EDFSEL, old`.
  As many instructions as the masking today, and it covers the overrun hook and the
  exceptions too. A debugger must save `EDFSEL` itself. Creating a task can stay
  masked: `amoadd` alone does not keep the slot count bounded, and the first arrival
  must be set at once.
- **The Forth's ring without masking**: each byte's place reserved by `amoadd`. The
  console that empties it runs only when no slot does.
- **A "hold" bit in the unit, written from U-mode**: while set, no task preempts; the
  unit puts it back at `EDFDONE`; the timer's interrupt, which cuts a task at its
  budget, still comes. It saves the two system calls of a critical section, some 60
  cycles, and leaves the other interrupts on. U-mode must not clear a hold it found
  set. Full SRP, a ceiling per resource, adds little over it, about the length of a
  section, and does not fit the event-driven tasks as it is: their relative deadline
  comes from the server and has no bound, so they would need the lowest level.

Other hardware for the kernel, ranked, the gains estimated:

42. **The hold bit** above.
43. **The task's entry and argument returned by the claim**: two loads fewer in the
    handler, 4 to 6 cycles of 22 to 26. On the read of the CSRs, part of the critical
    path.
44. **A stack pointer for each privilege**, as the Cortex-M's MSP and PSP: 3 to 4 cycles
    back to M-mode tasks under `EDF_UMODE`, 6 to 8 for U-mode tasks.
45. **`mepc`, `mstatus` and `meicontext` per register window**: 3 cycles of latency, 6
    per switch, at a risk to the clock (`mepc` to the PC). Close to items 1 and 5.
46. **Counters on the board**: the cycles an interrupt waits, the latency from release
    to claim per slot. No cycle saved, but the measure on the board itself.
47. **A hardware wait for `EDFSTART`**, a `wfi` woken by the arrival: the early
    release's jitter of 8 to 9 cycles made constant. Part of item 16.
48. **The deepest the stack went**, to size the one stack (the U-mode Forth has 1.6 KiB
    to spare).
49. **`EDFDONE` and the claim in one**: 1 to 2 cycles, at a high risk to the clock. Not
    recommended.

43 to 45 together might bring the latency without early release to 13 to 15 cycles,
a sum of estimates to be checked on the bench. The order: the measure, then the
`EDFSEL` rule and the ring by `amoadd`, which need no hardware, then 42, 43 and 44.

## All of Escapement's schedulers in hardware (reviewed 2026-12-16)

The goal: every scheduler of Escapement run by the unit, not only the hard kernel
under EDF. A study by Fable, read only, weighed what each needs. Its costs come from
the RTL and are estimates, except the unit's own: alone under yosys, `synth_ecp5`, it
takes 6,283 LUT4 and 2,159 FF with 8 slots, about 860 LUT4 and 250 FF a slot.

Event-driven tasks need no hardware. Escapement's do not go on from where they waited:
`OSSuspendSynchronousTask` ends the instance and drops its stack, as here. The deadline
is the same formula on both sides, the later of the last deadline and the time, plus
the workload. What differs is small: Escapement's `SIGNAL` marker is per event, the
unit's per slot, so the target keeps Escapement's queue of tasks per event and writes
`EDFREL` for the one it takes; releases at the same moment are served in another
order; ties go to the last arrived there, to the lowest slot here. And
`OSEndTask` must not return into the task, as Escapement's does not.

The soft kernel cannot run as it is. Each instance is mandatory or optional by a fixed
pattern, the first always mandatory. Optional ones wait behind the idle task, and run
only when no mandatory or event-driven instance is ready. Each is tested as it would
start: admitted, it takes its deadline and runs; refused, it is dropped. One never
started is replaced silently by the next. A skip bit per slot would let no optional
instance run, and a slot released by software would get the server's deadlines, not
its own. What fits is a level bit per slot, an optional instance being chosen only
when nothing of the first level is ready, with an accumulator per slot for the
pattern: start at k-1; on each arrival, mandatory if `acc + m >= k`; then `acc` is
`(acc + m) mod k`. Fable checked by script that it gives Escapement's pattern for every
m and k up to 255, without a multiply or a divide. The claim of an optional instance
promotes it; the handler runs the test with interrupts on, and writes `EDFDONE` to drop
it. About 33 FF and 40 LUT a slot, 13 % and 5 %.

What each scheduler needs:

| Kernel and scheduler | Hardware to add | Left to software |
|---|---|---|
| Hard, EDF | none; a CSR for the server's deadline | events, live tasks, FIFOs |
| Hard, DMS | a mode bit: the key is the relative deadline, set at release | none more |
| Soft, EDF and DMS | the level bit and the (m,k) accumulator | the admission test |
| Power-aware, EDF* | ties broken by a fixed total order, about 5 LUT | none more |
| Static speeds | a speed register per slot, the top slot's sent out | none more |
| OTE, DM_SLACK | budgets as work left; a release interrupt | the speed chosen |
| DRA, DR_OTE | a simulated queue: 15 to 20 % more of the unit | the slack summed |

One unit covers them all: per slot, a priority key written at release (the level, then
the deadline under EDF or the relative deadline under DMS), the (m,k) accumulator, a
speed register, and the budget counters already there. Shared: the mode bits, the
server's CSR, the release interrupt. About 40 FF and 100 LUT more a slot, without DRA,
some 15 % of the unit. Anything that touches the choice to preempt, the critical path
(`docs/edf.md`), must be computed ahead and registered with the best slot; the DMS key
is stored at release, not chosen in front of the comparators.

On the ULX3S the voltage stays fixed, so a slower clock saves nothing an idle with its
clock gated does not. The power policies would only check their slack computations
there; DRA's hardware waits for the Tiny Tapeout tile or a chip.

Deleting a task. `sw/edf/edf.c` hands out the slots with a counter and frees none:
there is no `OSDeleteTask`, as v0.2.0-rc1 had no live tasks. For a periodic task the
unit has what it needs: writing 0 to `EDFCFG` clears its periodic flag, so no instance
arrives again, and one that runs ends as usual; the slot is free once its active flag
falls. Software alone can do that. For an event-driven task it cannot: a release
waiting (`pending`) or kept (`signal`) survives the write, which clears only the
periodic flag, and would run after the delete. Until the hardware changes, the kernel
points the task's entry at an empty function and frees the slot after that last
instance. The fix is a bit of `EDFCFG` that clears `pending` and `signal`, a few LUT,
to be built with the rest of step 9's hardware.

The soft kernel builds for RISC-V today (`make ARCH=riscv KERNEL=SOFT`, EDF and DMS) and
has run on the Pico 2's Hazard3; `make port PORT_KERNEL=SOFT` builds it for the SoC, and
it ran on the board on 2026-12-16 (`fpga/README.md`, "On the board").

The order: run `make port KERNEL=SOFT` on the SoC as the software reference; the
target for the hard kernel under EDF, with no new hardware; the stored key and DMS; the
level bit and the (m,k) accumulator for the soft kernel; EDF*, the speed register and
the release interrupt, with OTE and DM_SLACK in software; DRA in hardware last, only
for the tile or a chip.

## The road from here (2026-12-16)

With U-mode built (`docs/umode.md`), the order chosen for what comes next, after a
review by Fable of a first draft:

0. **Settle what is built.** Done: the bus's error and HREADY are committed, the
   frequency measured again on them (f8b9a19), and `fpga/BOARD-CHECKS.md` expects 23.0
   cycles and has steps for U-mode and the Forth's faults.
1. **The board.** Done on 2026-12-16 but the I2C, which waits for a sensor
   (`fpga/README.md`, "On the board"): the simulation's figures to the cycle. The
   step across a KEEP `mret` lands in U-mode; the budgets stop while the debugger
   halts a task, and the unit's time, which ran on, now stops too (e359a70); the
   FT231X gives the console back after `openFPGALoader --detect`.
2. **A faster clock, set in one place.** Done on 2026-12-16: 18.75 MHz, 25 times 3/4,
   which divides 150 MHz for the I2C's counts, and a tick of 8 us, 150 cycles as on the
   RP2350; `fpga/clock.mk`'s default. Placed and routed at 22.29, 23.33 and 22.86 MHz on
   seeds 1 to 3, 19 % of margin at the least. On the board
   every check of step 1 passed again and an hour of `SoakEDF` (whose second, fixed at
   100,000 ticks, now follows the tick), the figures in cycles
   unchanged, the Forth's words 1.5 times faster. `FourSlotCoresPico2` and
   `ThreeSlotCoresPico2` still overrun: they read their buffer 32 times a millisecond,
   which wants about the 150 cycles a microsecond of a Pico 2, and no clock this ECP5
   reaches gives that. They stay not run on the board; `--tick-cycles 150` runs them in
   the simulation.
3. **A first version of the core**, v0.1, with the board's results.
4. **Starting from the flash**, with a SPI controller, so that the board boots alone;
   then the Forth's `SAVE` on the same controller. Today an image is loaded by
   OpenOCD and is lost at power-off.
5. **The board's SDRAM** (32 MiB, 64 on some revisions), unused today, behind a
   controller of its own and seen where the RP2350 puts its optional PSRAM, at
   0x11000000, so that the SoC stays the chip's. Too slow for the kernel's code, it
   would hold the Forth's dictionary and data under a PMP region, and lift the limit
   of 64 KiB below.
6. **Inputs**: GPIO_IN reads the board's buttons, GPIO 10 to 15, and the pins driven
   (2026-12-16); the Forth's `output`, `high`, `low`, `toggle` and `pins` reach SIO in
   U-mode through system call 3. Then an interrupt on an edge, SPI for devices, and
   PWM.
7. **The console over Bluetooth**, as the Pico W's, once the board has run over USB.
   The ULX3S's radio is an ESP32, wired to the FPGA by a serial line (`wifi_rxd` on
   K3, `wifi_txd` on K4). `top.v` would send the console to both the FTDI and the
   ESP32, the SoC unchanged. A small firmware on the ESP32 would offer the Pico W's
   Nordic UART service, the UUIDs `web/view.js` of escapement-forth asks for, and pass
   the bytes both ways. The page's console would work as it is; its timeline needs the
   trace's events (`0x1C`), which the SoC's Forth does not send yet.
8. **A Tiny Tapeout tile** (decided 2026-12-16), after v0.1. Not the SoC: a whole chip
   is out of reach for two, its cost is in the memories, the pads, the clock and the
   test, and a mistake costs a shuttle. The tile holds the EDF unit alone, its tasks'
   deadlines in registers, driven from outside over SPI, so that a microcontroller, or
   the board, runs the kernel against it. It would show the scheduler in silicon. To
   settle first: the tile's size against the unit's for a few tasks (yosys on the
   shuttle's PDK, IHP or GF180), and which shuttle is open then.
9. **All of Escapement on the core's scheduler** (decided 2026-12-16), after the board.
   Today the SoC runs Escapement two ways. Its own RISC-V port, `make port`, runs the
   hard kernel whole, FIFOs and synchronous tasks included, but schedules in software.
   And `sw/edf/Escapement.h` rewrites the part of the API that periodic tasks use, over
   Xh3edf; it was taken from v0.2.0-rc1 and does not follow Escapement as it changes.
   First, the soft kernel on the SoC: the RISC-V port already builds it
   (`KERNEL=SOFT`), and it ran on the board on 2026-12-16, 573.0 cycles from the arrival
   to the task where the hard kernel takes 460.0. Then a target for this core in
   Escapement itself, which keeps Escapement's API whole and gives only the scheduling
   to the core. Periodic tasks go to the slots, as now. Synchronous tasks and their
   events go to the unit's event tasks (TBS). `OSCreateTaskLive` and `OSDeleteTaskLive`
   fill or empty a slot while it runs. The FIFOs, buffers and `OSMalloc` stay as they
   are. Budgets, U-mode and the windows come as extensions. The Pico 2's examples would
   then all run on the hardware EDF, against their latencies in software. Last, remove
   `Escapement.h` from here once that target passes its tests. Then the other
   schedulers, each with a little hardware: "All of Escapement's schedulers in
   hardware" above gives what each needs and the order. The work is in Escapement's
   repository, through its pull requests.

Set aside for now. A DMA: nothing in Escapement's port or in the Forth asks for one,
the UART's 256-byte FIFO and its interrupt serve the console, and it would be a third
master on a SoC at 55 % of the FPGA; it waits for a workload that needs it, and the
SRAM's read registers would have to honour HREADY first. Zcmp: item 19 measured a few
cycles of 481, and the windows do most of what it does; `wfi` in the idle loop is
cheap and stays a candidate. Core 1 in U-mode: the four PMP regions are all used.
Core 1 watching core 0 and restarting it, as on the Pico: in U-mode a stuck word in a
slot is cut by the budget and one at the console holds only the console; the SoC
cannot reset core 0 alone, and the watchdog is there. Ctrl-C taken by the UART's
interrupt, an open question of `docs/umode.md`, is the better way.

Two limits to keep in mind on that road: the Forth in U-mode has 1.6 KiB to spare in its
half of the 64 KiB SRAM until step 5, and region 3 lets a word reach the watchdog, so a
soak of the U-mode Forth does not by itself show that the watchdog cannot be stopped.
## The three projects together (planned 2026-12-16)

Escapement, this core and escapement-forth depend on each other, and nothing pins
them. `make port` builds Escapement from whatever `~/projects/escapement` holds, and
`sw/forth` the Forth from its own checkout. The Forth pins Escapement as a submodule at
v0.1.0-17, 139 commits before v0.2.0. So three versions of the API live side by side:
the Forth on the Pico and the web on v0.1.0-17, the Forth here on `sw/edf/Escapement.h`,
a rewrite taken from v0.2.0-rc1, and Escapement at 0.2. The risk is escapement-forth#65,
its event-driven tasks, written twice with two meanings. A study by Fable gave this
order; the user decided the five points below.

Decided:
- **The target for this core** (step 9) lives on a branch of Escapement. It is tested
  by this core's runner, and merged only once this core is public, as Escapement's CI
  cannot run it.
- **The SoC's 8 slots**: 4 for the Forth's periods, 3 for events, 1 for a live task.
- **A new, clean repository** when this core goes public, after its v0.1 and the
  licence's notices. v0.1 itself is tagged here, a milestone before that (decided
  2026-12-16).
- **The Forth moves to Escapement v0.2 before #65**, not only before live tasks.
- **This core follows Escapement's tag v0.2.0** for every figure it publishes, and a
  job of the CI builds against Escapement's main too, to see drift without failing.

The order:
1. Now. Bring the Forth's checkout to its main, note the three commits each board run
   used, and keep the pico-sdk's notice in `sw/edf/edf_a.S` and `NOTICE` (be9ae79).
2. The board. `fpga/BOARD-CHECKS.md` at 12.5 MHz, its figures dated with the three
   commits; then 18.75 MHz; the CI on home's runner, pinned, then with the board; `make
   port KERNEL=SOFT` as the soft kernel's reference in software; then v0.1 of this core.
3. Soon after. The GPIO's inputs; the masking measured, then the `EDFSEL` rule and the
   Forth's ring by `amoadd`; the Forth on Escapement v0.2; #65 on the SoC then the web,
   through a platform interface of the Forth that hides which API is below; the target
   for the hard kernel under EDF; the `EDFCFG` bit that clears a release, then v0.2 of
   this core. Escapement's small issues (#202, #195, #194, #179) fit in between.
   Also more slots, 12 rather than 8 (below).
4. Medium term. The Forth here on the target, then `sw/edf/Escapement.h` removed; #65
   on the Pico and the timeline's rows for events; booting from the flash; the console
   over Bluetooth; the SDRAM; DMS, then the soft kernel in hardware; Escapement's #23 on
   the Hazard3; live tasks and `wfi` in the Forth.
5. Long term. Publication; EDF* and the speeds; the Tiny Tapeout tile; DRA in hardware;
   SPI and PWM.

Not to do: add to `sw/edf/Escapement.h` (it is frozen, to be removed); new hardware
before the board and the masking measured; GPIO, SPI or Bluetooth before v0.1 (the
GPIO's inputs went in before it all the same, 9cbe0d3, and stay: decided 2026-12-16); the soft,
power-aware or DMS kernels in the Forth; merge into Escapement code its CI cannot run;
publish a figure of the board without the three commits beside it.

More slots (2026-12-16, checked by Fable). The unit takes 1 to 16 slots: `EDF_SLOTS`
is one parameter, 8 in the SoC, and its CSRs already have room for 16 (16 interrupt
lines, `EDFOVR`'s overruns in 15:0 and budgets in 31:16). The unit alone under yosys,
`synth_ecp5`:

| Slots | LUT4 | FF |
|---|---:|---:|
| 2 | 2,243 | 727 |
| 4 | 3,797 | 1,210 |
| 8 | 6,283 | 2,159 |
| 12 | 9,272 | 3,108 |
| 16 | 12,066 | 4,040 |

A slot costs about 710 LUT4 and 237 FF. The parameter is set per core
(`hazard3_config_inst.vh`), and core 1's unit serves nothing today: `sw/edf` runs on
core 0 alone, the Forth leaves core 1 in reset, and Escapement's port schedules in
software. So 12 slots on core 0 and 2 on core 1 take 11,515 LUT4, 8 % less than the two
units of 8 today (12,566); 1 slot on core 1 gives back some more. `fpga/Makefile`
lets core 1's configuration differ from core 0's by one line only; that check must
allow `EDF_SLOTS` too. The risk is the frequency: the selection compares every slot
in one cycle. 4 slots instead of 8 changed nothing, but 16 was never built, and the
worst seed has 12 % to spare above 18.75 MHz. With register windows, 13 tasks at most
can preempt each other, so with more than 13 slots the kernel must refuse a set that
could nest deeper. The choice: 12 on core 0, 1 or 2 on core 1. After the board, build
it, and 16 too, on three seeds each, about an hour a build.

Pinned versions (2026-12-16). `sw/deps.mk` names the commits of Escapement and of
escapement-forth this core is built against, Escapement's tag v0.2.0 and the Forth's
main of the day. `sw/edf/Makefile` and `sw/forth/Makefile` include it, and check that
their checkouts hold those commits with no change: a warning if not, an error with
`STRICT=1`, for the CI. `tools/fpga_run.py` prints the three commits beside its
figures. On the runner, a `git worktree` at the pinned commit serves, without the
network.

The Forth's budget by `EDFRUN` (2026-12-16, checked by Fable). The Forth checks a
word's budget at NEXT every 16 words (`src/forth.c`), with three CSR reads and a
divide on the SoC; the 13 % of its README was measured on a Pico W, not here. The
hardware budget is no help: it ends the whole slot, and the platform then marks the
word stalled for good, while a slot carries 4 words. `EDFRUN`, which U-mode may read,
counts the cycles of the task on top: the check at NEXT becomes one CSR read against
a budget in cycles, and a trial's measure a difference of two reads, the kernel's
entries left out. That needs no hardware, only a hook for the platform in
`src/forth.c`. Limits: `EDFRUN` saturates at 2^24 cycles, 0.9 s at 18.75 MHz, and the
8 us a release costs, measured with the kernel's entries in, must be measured again.
With the Forth on Escapement v0.2, and the masking measured.

Releases by time and by a device (2026-12-16, checked by Fable), after the board, the
GPIO's inputs and #65 on the SoC. Both mean new bits of `EDFCFG`, where only bit 0 is
written today; they are designed together with the bit that clears a release
(above), as the Tiny Tapeout tile will fix the map of the registers.
- **A release at a time**, for #65's `after`. A one-shot exists already in software:
  write `EDFARR`, set `EDFCFG` to 1, and clear it in the instance. But that gives the
  deadline of a periodic task, outside the server, while the Pico's
  `OSScheduleTimerEvent` wakes an event-driven task, with the server's deadline, and
  #65's admission rests on the server's bound. So the bit makes an event-driven slot
  take the `pending` path at `arrival[s]`, then falls: about 1 FF and 2 LUT a slot.
  `EDFLEAD` must not apply to it, though the comparison includes it today. One time
  waits per slot, where Escapement's alarms take several.
- **A release by a device's interrupt line**, for #65's `on-i2c` and edges. A register
  per slot names a line; while the line is high and the slot neither active nor waiting,
  the unit arms `pending`, and the server then releases it, one a cycle, as now: no new
  path before the selection. On an edge instead, a task cut by its budget before it
  clears its device would leave the line high, and the slot would never run again. A
  line stuck high is bounded by the server but starves the other events, so a count of
  such releases goes with it. The gain is not latency, some 4 to 5 us down to 2 at 12.5
  MHz (2.7 to 3.3 down to 1.3 at 18.75), but no ISR at all: none preempts a task of an
  earlier deadline, and the Forth in U-mode needs no ISR in C. The U-mode task clears
  its device through PMP region 3. About 7 FF and 20 LUT a slot. Escapement's
  `OSScheduleSuspendedTask`, which picks a task among several per event, does not map
  onto it: it is for an event of one slot, as the Forth's are. Today no device has a
  line to give: the I2C has no interrupt, GPIO_IN has none yet, the console polls the
  UART.
