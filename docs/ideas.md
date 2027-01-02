# Design notes: ideas weighed

What this core could change for Escapement: the list of ideas the project started
from, and the studies made since of what to build next. It is a notebook of
candidates, not a plan: [ROADMAP.md](../ROADMAP.md) says what is planned and in what
order, and [beyond.md](beyond.md) develops the six ideas the design came from.

Unless a note says "built" or "measured", nothing here exists: the costs and gains
are estimates read from the code.

- [What was built from the list](#what-was-built-from-the-list)
- [The list](#the-list)
- [Masking less](#masking-less)
- [Other hardware for the kernel](#other-hardware-for-the-kernel)
- [All of Escapement's schedulers in hardware](#all-of-escapements-schedulers-in-hardware)
- [Deleting a task](#deleting-a-task)
- [More slots](#more-slots)
- [The Forth's budget by EDFRUN](#the-forths-budget-by-edfrun)
- [Releases by time and by a device](#releases-by-time-and-by-a-device)
- [The three projects together](#the-three-projects-together)
- [Set aside](#set-aside)

## What was built from the list

The list below was gathered before any design, against a profile of Escapement's
path from an alarm to a task: 478 cycles, of which the kernel's scheduling round is
268 ([results.md](results.md#where-the-cycles-go-in-software)).

| Ideas | What became of them |
|---|---|
| 5 | built, as register windows per trap level ([edf.md](edf.md), "Register windows") |
| 9, 10, 11, 12, 15 | built, as one mechanism: Xh3edf ([edf.md](edf.md)) |
| 13, 14 | in part: the unit flags overruns, not missed deadlines; its time is 32 bits, not 64 |
| 32 | built: budgets ([edf.md](edf.md), "Budgets") |
| 17, 18, 19 | weighed on the bench: some 10 cycles of 481 together ([results.md](results.md#where-the-cycles-go-in-software)) |
| 2 | already done in software between external interrupts (below) |

## The list

### Entering and leaving interrupts

1. **Hardware stacking, as on the Cortex-M.** On entry the core stores ra, t0-t6,
   a0-a7, `mepc` and `mstatus` itself; `mret` restores them. Alone it gains little:
   some 18 stores at one word a cycle, against 26 cycles in software.
2. **Tail-chaining**, with 1. A pending interrupt taken on `mret` skips the restore
   and the store that follows. The profile has this very case: the timer's interrupt
   restores its registers, then the soft interrupt's handler saves them again. Some
   40 to 50 cycles, a guess. Between external interrupts Escapement's port already
   does it: `ExternalDone` takes the next one from `meinext` without leaving, and the
   kernel's soft timer interrupt, an external one, rides on that. The machine
   software interrupt of the context switch is the one taken after an `mret`.
3. **Late arrival**, with 1: an interrupt of higher priority arriving while the frame
   is stored takes the frame over.
4. **Stacking in parallel with the fetch** of the vector and of the handler's first
   instructions: the core has separate instruction and data ports.
5. **A register file per preemption level** (Xh3irq has 16 levels): taking an
   interrupt switches banks and stores nothing. Some 80 to 120 cycles, at the cost of
   area.
6. **Dirty registers**: a bit per register written since the last save, so a save
   stores only those; or a save engine that drains them to memory in the background,
   on cycles the data port leaves free.
7. **A vector per interrupt, straight to its driver** (as RISC-V's CLIC): no
   `ExternalDispatch` nor `_OSIOHandler` in between. Part of the driver's 49 cycles.
8. **The alarm acknowledged by the hardware** on entry, so the driver writes no APB
   register (each write costs 4 cycles).

### The scheduler in hardware

The kernel's round is the largest stretch, 56 % of the path.

9. **A ready queue in hardware**: a priority queue ordered by deadline, comparing
   deadlines across the wrap of the time (`TIME_MASK`), insertion and removal of the
   head in a few cycles, read and written as a peripheral of the core or as custom
   instructions.
10. **An arrival queue in hardware**: it compares the next arrivals with the time,
    moves arrived tasks into the ready queue itself and arms its own alarm. The round
    shrinks to reading the head of the ready queue.
11. **The preemption decided in hardware**: a comparator of the arriving deadline
    with the running task's raises the context switch directly.
12. **A whole scheduler in hardware** (as the HW-RTOS of Renesas' R-IN32, or nMPRA in
    the literature): at an arrival the hardware chooses the task and, with 5,
    switches to it. The kernel keeps the admission, the API and the configuration.
    The latency would fall to tens of cycles.
13. **A deadline register per running task** and an interrupt on a deadline missed:
    overrun detection for free.

### Time

14. **A local time base of 64 bits**, read in a cycle, in place of TIMER0's TIMERAWL
    over the APB (3 cycles a read) and of the 2^30 wrap that `_OSTimerIsOverflow`,
    `_OSGetActualTime` and `Alarm1Handler` handle.
15. **The alarm's comparator inside the core**, so arming it costs no APB write.
16. **An instruction "wait until time T"**: the idle task sleeps until the next
    arrival with nothing to arm.

### Memory and pipeline

17. **The kernel's data and stacks in another SRAM bank than its code**, so the two
    ports never collide. The contention costs 5 to 8 cycles on this path (the bench
    without it, `--no-contention`). A link script could do part of it on the RP2350
    as it is.
18. **The handlers' code in SRAM8 or SRAM9**, whole banks of their own.
19. **The RP2350's extensions in the build** (Zba, Zbb, Zbs, Zbkb, Zcb, Zcmp):
    Escapement builds RV32IMAC. Zcmp's `cm.push`/`cm.pop` store and load ra and
    s0-s11 in one instruction. On the chip as it is.
20. **A data port of 64 bits**: two registers a cycle for every save and restore.
21. **Custom instructions for the kernel's hot operations**: the comparison of two
    deadlines across the wrap, a step of the sorted insertion, a lock-free enqueue.
22. **The interrupt path held in a small local memory or a locked fetch buffer**, so
    its first instructions arrive with no wait.
23. **A branch predictor tuned on the kernel's paths**, or larger.

### Lock-free mechanisms

24. **A reservation the kernel can rely on**: what an LR/SC pair guarantees across an
    interrupt said and kept by the core, so the kernel's retries are bounded.
25. **A double-word compare-and-swap**, which would simplify the queues.
26. **The FIFO queues, the 3-slot and the 4-slot buffers in hardware**, as SIO's
    FIFOs: a write or a read in a cycle, between tasks and between cores.
27. **A small hardware transactional memory** for the few critical sections left.

### Energy (the power-aware kernel)

28. **The change of speed in hardware**: a speed per task in its TCB, applied by the
    core at the context switch.
29. **Execution time and slack counted in hardware**, which DRA, DR_OTE and OTE
    compute in software.
30. **A sleep until the next arrival**, its clocks gated and its wake-up exact.

### Observing and protecting

31. **A trace of the scheduler's events** in hardware, timestamped into a ring
    buffer, read without stopping the core. The unit already knows the task that runs
    (`EDFRUN`), so it could feed Escapement Forth's timeline with no instruction in
    the tasks, and show the kernel and the idle time too. Not for the cost: on a Pico
    2, `TraceNote` takes 0.76 us an instance, 0.08 % of core 0 on the 1 ms task,
    which is why the same idea for the Pico 2 was dropped (escapement-forth#58, 2026-12-02).
32. **An execution-time counter per task**, with a budget and an interrupt when it
    runs out: `ChargeRunning` and `EndRunning` in hardware, and the WCET measured for
    free.
33. **The PMP reloaded at each context switch** from the TCB: a stack guard per task.
34. **The (m,k)-firm counters of the soft kernel** in hardware. Built on 2027-01-01
    ([mk-firm.md](mk-firm.md)).

### Further out

35. **One hardware thread per task** (a barrel processor, as XMOS's xCORE): 8 or 16
    contexts, the one with the nearest deadline issuing. No context switch at all.
36. **A kernel core**: a second, small core or a microcoded engine runs the scheduler
    alongside, and the core of the tasks never runs kernel code.
37. **Global EDF over both cores in hardware**, the ready queue shared.
38. **A precision-timed core** (the PRET machines): every path of constant length,
    the latency the same at each instance, its bound computed rather than measured.
39. **A bound proved**: the core and the kernel's path modelled together, and a proof
    that an alarm reaches its task within N cycles.
40. **The task set itself compiled into hardware** by high-level synthesis, for a
    system whose tasks never change.
41. **Clockless logic** for the idle task and the wake-up.

## Masking less

Interrupts are masked today in two places. The kernel masks around each access to a
slot (`EDFSEL`, then the slot's registers, `sw/edf/edf.c`), because a task that
preempts could change `EDFSEL` in between. Applications mask around shared data, as
the Forth does for the ring its slots print into (`ForthMask`), through a system call
in U-mode. What could replace this, read from the code, nothing yet simulated:

- **Measure first.** The sections around `EDFSEL` are 5 to 8 instructions. The
  longest are probably elsewhere: the handler's entry until it unmasks, the overrun
  handler with its hooks, the Forth's `Measure`. A monitor in `soc_sim` would count
  the cycles where an interrupt is pending and not taken, by the PC where the masking
  began, under `CheckEDFW`, `LatencyTickW` and the U-mode Forth running `hub.fs`.
  Done for the first two, and for Escapement's kernel: once started, no interrupt waited
  on a masked section ([results.md](results.md#where-interrupts-are-masked)). Nor did
  one under the U-mode Forth. Its `ForthMask`, which clears a bit of `mie`, held the
  external interrupts back 173 cycles at most, with none waiting. `hub.fs` was not run.
- **`EDFSEL` without masking, with no hardware.** Stacking `EDFSEL` with the running
  tasks would not be enough: the overrun hook is not a task, and `OSGetTaskCycles`
  writes `EDFSEL`. Since tasks and hooks nest and run to completion, a rule is
  enough: each function does `old = csrrw EDFSEL, slot`, its accesses, then `csrw
  EDFSEL, old`. As many instructions as the masking today, and it covers the overrun
  hook and the exceptions too. A debugger must save `EDFSEL` itself. Creating a task
  can stay masked: `amoadd` alone does not keep the slot count bounded, and the first
  arrival must be set at once.
- **The Forth's ring without masking**: each byte's place reserved by `amoadd`. The
  console that empties it runs only when no slot does.
- **A "hold" bit in the unit, written from U-mode**: while set, no task preempts; the
  unit puts it back at `EDFDONE`; the timer's interrupt, which cuts a task at its
  budget, still comes. It saves the two system calls of a critical section, some 60
  cycles, and leaves the other interrupts on. U-mode must not clear a hold it found
  set. Full SRP, a ceiling per resource, adds little over it, about the length of a
  section, and does not fit the event-driven tasks as it is: their relative deadline
  comes from the server and has no bound, so they would need the lowest level.

## Other hardware for the kernel

Ranked, the gains estimated. The numbering continues the list's.

42. **The hold bit** above.
43. **The task's entry and argument returned by the claim**: two loads fewer in the
    handler, 4 to 6 cycles of 22 to 26. On the read of the CSRs, part of the critical
    path.
44. **A stack pointer for each privilege**, as the Cortex-M's MSP and PSP: 3 to 4
    cycles back to M-mode tasks under `EDF_UMODE`, 6 to 8 for U-mode tasks.
45. **`mepc`, `mstatus` and `meicontext` per register window**: 3 cycles of latency,
    6 per switch, at a risk to the clock (`mepc` to the PC). Close to items 1 and 5.
46. **Counters on the board**: the cycles an interrupt waits, the latency from
    release to claim per slot. No cycle saved, but the measure on the board itself.
47. **A hardware wait for `EDFSTART`**, a `wfi` woken by the arrival: the early
    release's jitter of 8 to 9 cycles made constant. Part of item 16.
48. **The deepest the stack went**, to size the one stack (the U-mode Forth has 1.6
    KiB to spare).
49. **`EDFDONE` and the claim in one**: 1 to 2 cycles, at a high risk to the clock.
    Not recommended.

43 to 45 together might bring the latency without early release to 13 to 15 cycles,
a sum of estimates to be checked on the bench. The order: the measure, then the
`EDFSEL` rule and the ring by `amoadd`, which need no hardware, then 42, 43 and 44.

## All of Escapement's schedulers in hardware

The goal: every scheduler of Escapement run by the unit, not only the hard kernel
under EDF. The costs below come from the RTL and are estimates, except the unit's
own: alone under yosys, `synth_ecp5`, it takes 6,283 LUT4 and 2,159 FF with 8 slots
([results.md](results.md#the-unit-alone-by-number-of-slots)).

**Event-driven tasks need no hardware.** Escapement's do not go on from where they
waited: `OSSuspendSynchronousTask` ends the instance and drops its stack, as here.
The deadline is the same formula on both sides, the later of the last deadline and
the time, plus the workload. What differs is small:

- Escapement's `SIGNAL` marker is per event, the unit's per slot, so a target for
  this core keeps Escapement's queue of tasks per event and writes `EDFREL` for the
  one it takes;
- releases at the same moment are served in another order;
- ties go there to the last arrived, and to the one created first of those that arrive
  together; here, with ties on, to the highest slot;
- `OSEndTask` must not return into the task, as Escapement's does not.

**The soft kernel cannot run as it is.** What follows is the first sketch:
[mk-firm.md](mk-firm.md) says what was built instead, on 2027-01-01. Each instance is
mandatory or optional by a fixed pattern, the first always mandatory. Optional ones wait behind the idle task,
and run only when no mandatory or event-driven instance is ready. Each is tested as
it would start: admitted, it takes its deadline and runs; refused, it is dropped. One
never started is replaced silently by the next. A skip bit per slot would let no
optional instance run, and a slot released by software would get the server's
deadlines, not its own.

What fits is a level bit per slot, an optional instance being chosen only when
nothing of the first level is ready, with an accumulator per slot for the pattern:
start at k−1; on each arrival, mandatory if `acc + m >= k`; then `acc` is `(acc + m)
mod k`. A script checked that it gives Escapement's pattern for every m and k up to
255, without a multiply or a divide. The claim of an optional instance promotes it;
the handler runs the test with interrupts on, and writes `EDFDONE` to drop it. About
33 FF and 40 LUT a slot, 13 % and 5 %.

**What each scheduler needs:**

| Kernel and scheduler | Hardware to add | Left to software |
|---|---|---|
| Hard, EDF | none; a CSR for the server's deadline | events, live tasks, FIFOs |
| Hard, DMS | built on 2026-12-31, `EDFCTRL` bit 3 ([edf.md](edf.md#deadline-monotonic-priorities)) | none more |
| Soft, EDF and DMS | built on 2027-01-01, `EDF_MK` ([mk-firm.md](mk-firm.md)) | the admission test |
| Power-aware, EDF* | ties broken by a fixed total order, about 5 LUT | none more |
| Static speeds | a speed register per slot, the top slot's sent out | none more |
| OTE, DM_SLACK | budgets as work left; a release interrupt | the speed chosen |
| DRA, DR_OTE | a simulated queue: 15 to 20 % more of the unit | the slack summed |

One unit covers them all: per slot, a priority key written at release (the level,
then the deadline under EDF or the relative deadline under DMS), the (m,k)
accumulator, a speed register, and the budget counters already there. Shared: the
mode bits, the server's CSR, the release interrupt. About 40 FF and 100 LUT more a
slot, without DRA, some 15 % of the unit. Anything that touches the choice to
preempt, the critical path ([results.md](results.md#where-the-frequency-goes)), must
be computed ahead and registered with the best slot; the DMS key is stored at
release, not chosen in front of the comparators.

On the ULX3S the voltage stays fixed, so a slower clock saves nothing an idle with
its clock gated does not. The power policies would only check their slack
computations there; DRA's hardware waits for the Tiny Tapeout tile or a chip.

The soft kernel is the software reference: Escapement's port builds it for RISC-V
(`make -C sw/edf port PORT_KERNEL=SOFT`), and it has run on the board
([results.md](results.md#escapements-soft-kernel)).

## Deleting a task

`sw/edf/edf.c` hands out the slots with a counter and frees none: there is no
`OSDeleteTask`.

- **A periodic task** can be deleted by software alone. Writing 0 to `EDFCFG` clears
  its periodic flag, so no instance arrives again, and one that runs ends as usual;
  the slot is free once its active flag falls.
- **An event-driven task** could not: a release waiting (`pending`) or kept
  (`signal`) survived the write, which clears only the periodic flag, and would have
  run after the delete. Built on 2026-12-20: bit 5 of `EDFCFG`, written 1, clears
  both (`docs/xh3edf.md`, "EDFCFG"; `sim/unit/tb_edf_clear.v`). An instance already
  released still runs to its end.

## More slots

The unit takes 1 to 16 slots: `EDF_SLOTS` is one parameter, 8 in the SoC, and its
CSRs already have room for 16 (16 interrupt lines, `EDFOVR`'s overruns in 15:0 and
budgets in 31:16). A slot costs about 770 LUT4 and 270 FF
([results.md](results.md#the-unit-alone-by-number-of-slots)). The sizes of this section
are of units without the (m,k)-firm slots, which the SoC's have: 7,425 LUT4 each, for
6,988 here.

The parameter is set per core (`hazard3_config_inst.vh`), and core 1's unit serves
nothing today: `sw/edf` runs on core 0 alone, the Forth leaves core 1 in reset, and
Escapement's port schedules in software. So 12 slots on core 0 and 2 on core 1 take
12,973 LUT4, 7 % less than the two units of 8 today (13,976); 1 slot on core 1 gives
back some more.

What it needs, and risks:

- `fpga/Makefile` lets core 1's configuration differ from core 0's by one line only;
  that check must allow `EDF_SLOTS` too.
- The frequency: the selection compares every slot in one cycle. 4 slots instead of
  8 changed nothing, but 16 was never built, and the worst of four seeds has 8.6 %
  to spare above 18.75 MHz (2027-01-01).
- With register windows and the (m,k)-firm slots, the core refuses more than 12 slots
  ([mk-firm.md](mk-firm.md)). Without the latter, 13 tasks at most can preempt each other,
  so with more than 13 slots the kernel must refuse a set that could nest deeper.
- Escapement's target for this core takes the unit at 8 slots: it refuses to build
  above, its start refuses a unit of another size, and it gives the devices the
  priorities from 8 to 15, so it must change with the unit.

The choice: 12 on core 0, 1 or 2 on core 1; then build it, and 16 too, without the
(m,k)-firm slots, on three seeds each, about an hour a build. The 8 slots are meant to be
shared as 4 for the Forth's periods, 3 for events and 1 for a live task.

## The Forth's budget by EDFRUN

Escapement Forth checks a word's budget at NEXT every 16 words (`src/forth.c`), with
three CSR reads and a divide on the SoC; the 13 % of its README was measured on a
Pico W, not here. The hardware budget is no help as it is: it ends the whole slot,
and the platform then marks the word stalled for good, while a slot carries 4 words.

`EDFRUN`, which U-mode may read, counts the cycles of the task on top: the check at
NEXT becomes one CSR read against a budget in cycles, and a trial's measure a
difference of two reads, the kernel's entries left out. That needs no hardware, only
a hook for the platform in `src/forth.c`.

Limits: `EDFRUN` saturates at 2^24 cycles, 0.9 s at 18.75 MHz, and the 8 us a release
costs, measured with the kernel's entries in, must be measured again.

## Releases by time and by a device

Both mean new bits of `EDFCFG`, where bit 0 and, since 2026-12-20, the bit that clears a
release ([above](#deleting-a-task)) are written. They are to be designed together, as
a Tiny Tapeout tile would fix the map of the registers.

- **A release at a time**, for escapement-forth#65's `after`. A one-shot exists
  already in software: write `EDFARR`, set `EDFCFG` to 1, and clear it in the
  instance. But that gives the deadline of a periodic task, outside the server, while
  the Pico's `OSScheduleTimerEvent` wakes an event-driven task, with the server's
  deadline, and #65's admission rests on the server's bound. So the bit makes an
  event-driven slot take the `pending` path at `arrival[s]`, then falls: about 1 FF
  and 2 LUT a slot. `EDFLEAD` must not apply to it, though the comparison includes it
  today. One time waits per slot, where Escapement's alarms take several.
- **A release by a device's interrupt line**, for #65's `on-i2c` and edges. A
  register per slot names a line; while the line is high and the slot neither active
  nor waiting, the unit arms `pending`, and the server then releases it, one a cycle,
  as now: no new path before the selection. On an edge instead, a task cut by its
  budget before it clears its device would leave the line high, and the slot would
  never run again. A line stuck high is bounded by the server but starves the other
  events, so a count of such releases goes with it. The gain is not latency, some 4
  to 5 us down to 2 at 12.5 MHz (2.7 to 3.3 down to 1.3 at 18.75), but no ISR at all:
  none preempts a task of an earlier deadline, and the Forth in U-mode needs no ISR
  in C. The U-mode task clears its device through PMP region 3. About 7 FF and 20 LUT
  a slot. Escapement's `OSScheduleSuspendedTask`, which picks a task among several
  per event, does not map onto it: it is for an event of one slot, as the Forth's
  are. Today the pins have a line, IO_IRQ_BANK0, but the I2C has none and the console
  polls the UART. The kernel of `sw/edf` already releases a task from a pin's edge,
  through a short handler in M-mode (`EDF_DEVICES`, [edf.md](edf.md#the-kernel)): 84
  cycles from the pin to the task, 64 with windows. The unit would do without that
  handler.

## The three projects together

Escapement, this core and escapement-forth depend on each other. Three versions of
Escapement's API live side by side: escapement-forth on the Pico and the web pins
Escapement as a submodule at v0.1.0-17, 139 commits before v0.2.0; the Forth here ran on
`sw/edf/Escapement.h`, a rewrite taken from v0.2.0-rc1, until 2026-12-22, and runs on
Escapement's target for this core since; and Escapement itself is at 0.3.1. The risk is a
feature written twice with two meanings, escapement-forth#65's event-driven tasks first
of all.

The rules that follow from it:

- **Pinned versions.** `sw/deps.mk` names the commits of Escapement and of
  escapement-forth this core is built against, each on its main. `sw/edf/Makefile`
  and `sw/forth/Makefile` include it, and
  check that their checkouts hold those commits with no change: a warning if not, an
  error with `STRICT=1`. `tools/fpga_run.py` prints the three commits beside its
  figures. A `git worktree` at the pinned commit serves, without the network.
- **No figure of the board is published without the three commits beside it.**
- **`sw/edf` is a test kernel**, not a second Escapement: its header is its own since
  2026-12-25, and no part of Escapement's API is added to it
  ([ROADMAP.md](../ROADMAP.md), step 10).
- **The target for this core lives in Escapement**, on its main since 2026-12-20. Its CI
  builds it and runs its kernel on a model of the unit; `tools/sim_check.sh` here runs
  its `LatencyPico2`, six checks over its kernel and the Forth on it on the simulated
  SoC.
- **escapement-forth is still to move to Escapement v0.2.** #65's events came first, on
  2026-12-24.
- **Not in the Forth:** the soft, power-aware or DMS kernels.

[ROADMAP.md](../ROADMAP.md) gives the order of the work across the three.

## Set aside

- **A DMA.** Nothing in Escapement's port or in the Forth asks for one, the UART's
  256-byte FIFO and its interrupt serve the console, and it would be a third master
  on a SoC at 55 % of the FPGA. It waits for a workload that needs it, and the SRAM's
  read registers would have to honour HREADY first.
- **Zcmp.** Idea 19 measured a few cycles of 481, and the windows do most of what it
  does.
- **Core 1 in U-mode.** The four PMP regions are all used.
- **Core 1 watching core 0 and restarting it, as on the Pico.** In U-mode a stuck
  word in a slot is cut by the budget and one at the console holds only the console;
  the SoC cannot reset core 0 alone, and the watchdog is there. Ctrl-C taken by the
  UART's interrupt, an open question of [umode.md](umode.md), is the better way.
- **`wfi` in the idle loop** is cheap and stays a candidate.
