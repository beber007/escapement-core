# Xh3edf: the core schedules the tasks

The core contains an earliest-deadline-first (EDF) scheduler. It releases tasks,
picks the one to run, and preempts. Each task runs as the handler of an interrupt
that the core raises. This page explains the design: the scheduler unit, the register
windows, the kernel that drives them, early release, and budgets.

For the registers bit by bit, see the [Xh3edf reference](xh3edf.md). For tasks in
U-mode, see [umode.md](umode.md). The terms are defined in the
[glossary](glossary.md).

- [Why a task can be a handler](#why-a-task-can-be-a-handler)
- [The unit](#the-unit)
  - [Event-driven tasks](#event-driven-tasks)
  - [The registers](#the-registers)
  - [Differences from Escapement's kernel](#differences-from-escapements-kernel)
- [Register windows](#register-windows)
- [The kernel](#the-kernel)
- [Early release](#early-release)
- [Budgets](#budgets)
- [Verification](#verification)
- [Cost](#cost)
- [Measured](#measured)
- [On a board](#on-a-board)

## Why a task can be a handler

In Escapement, tasks nest like interrupt handlers. All tasks share one stack, and
each task instance runs to completion: a preempted task waits until the task that
preempted it has finished
([beyond.md](beyond.md), "What the code says, and the ideas rest on").
An interrupt controller with preemption levels nests its handlers in exactly the same
way.

So a task can simply be an interrupt handler. The kernel's ready queue, arrival queue, timer driver and
context switch then shrink to one rule in hardware: run the ready task with the
earliest deadline, if it is earlier than the running task's.

This is idea 2 of [beyond.md](beyond.md); register windows are idea 1 and early
release idea 3.

## The unit

The unit is `hazard3/hdl/hazard3_edf.v`, instantiated in `hazard3_csr.v` under
`EXTENSION_XH3EDF`.

- **Slots.** The unit has `EDF_SLOTS` slots (8 on the bench and the SoC), one per
  task. A slot holds the task's next arrival, its period (0 for an event-driven task),
  its relative deadline and, once released, its absolute deadline. It has five flags:
  periodic, ready, active (released and not yet ended), and two for the releases that
  wait ([xh3edf.md](xh3edf.md#slot-registers)); with `EDF_MK`, a sixth, for an optional
  instance that waits.
- **Time.** A 32-bit tick counter, advancing every `EDFCTRL[31:16] + 1` cycles: 150
  on the bench (one microsecond at 150 MHz) and 150 on the SoC (8 µs at 18.75 MHz).
  Comparisons are wrap-safe as long as no two times compared are 2^31 ticks apart, so
  Escapement's handling of the 2^30 wrap (`_OSTimerIsOverflow`, alarm 1) has no
  counterpart here.
- **The time under a debugger.** The time stops while the debugger halts the core, as
  `dcsr.stoptime` (which Hazard3 reads as 1) requires. Both the tick and the cycles
  toward the next one (`EDFPHASE`) freeze, so time resumes at the exact cycle where it
  stopped: a halt causes no release and no overrun. A single step runs the time for the
  cycles of its instruction. Each core's unit stops with its own core, while the SoC's
  TIMER0 stops when either core is halted: after a halt of one core, the two cores'
  `EDFTIME` differ by its length.
- **Releases.** Every cycle, each slot compares its arrival with the time (plus
  `EDFLEAD`, see [Early release](#early-release)). On arrival, a periodic slot becomes
  ready and active, its absolute deadline is the arrival plus the relative deadline,
  and its next arrival moves one period on. An optional arrival of an (m,k)-firm slot
  leaves it waiting instead ([mk-firm.md](mk-firm.md)).
- **Overruns.** If a periodic task is still active when its next instance arrives, the
  task overruns, as in Escapement. The unit sets the slot's bit in `EDFOVR` and skips
  that release, so the task is next released one period later. The instance under way
  keeps its deadline. While a bit of `EDFOVR` is set, the unit raises the core's timer
  interrupt (`mip.MTIP`), whose handler calls the kernel's overrun hook.
- **Selection.** Among the ready slots, the unit picks the one with the earliest
  deadline; the lowest slot number wins a tie. The selection is computed over all
  slots and registered, so it is one cycle old.
- **Stack of running tasks.** Up to 16 levels deep, with the running task on top. With
  16 register windows the limit is 13, so that the code under the tasks keeps its
  window, and the overrun handler and an exception still have one each.
- **Request.** With *d* tasks on the stack, the unit raises line *d* (external
  interrupt `EDF_IRQ_BASE + d`, 64 + *d* on the bench, at Xh3irq priority *d*). It
  raises it when the selected slot's deadline is earlier than the running task's, or
  equal if `EDFCTRL` bit 1 is set. With no task running, any ready slot raises it. The
  handler of line *d* runs at level *d* + 1: line *d* + 1 can preempt it, lower lines
  cannot. A kernel that uses the (m,k)-firm slots gives each line one priority more, and
  0 to the last line, which then asks for the admission test
  ([mk-firm.md](mk-firm.md#in-the-kernel)).
- **Claim and end.** Reading `EDFNEXT` pushes the selected slot, if it still preempts,
  and returns its number, or bit 31 if nothing preempts. Writing `EDFDONE` pops the
  task on top and ends its instance.

### Event-driven tasks

Software releases an event-driven slot by writing its number to `EDFREL`. `EDFREL`
ignores a periodic slot.

As in Escapement, a total bandwidth server (TBS) gives the deadlines: the later of
the release and the last deadline the server gave, plus the slot's relative deadline.
That relative deadline plays the part of Escapement's workload: the task's execution
time over the share of the processor left to event-driven tasks. The server's last
deadline is one register shared by all slots, kept from falling behind the time.

- A release that comes before the slot's previous deadline waits for it. The unit
  then makes the release itself.
- A release that finds the slot active, or a release already waiting, is kept. It
  releases the slot when its instance ends, as Escapement's `OSScheduleSuspendedTask`
  leaves its `SIGNAL` marker for a task not suspended.
- A second release behind a kept one is lost, as a second signal is.

Escapement keeps that marker per event, which several tasks may wait on. The unit
keeps it per slot, which is the same only with one task per event.

The unit makes one such release a cycle: that of `EDFREL` or `EDFDONE` first, then
the waiting slot of lowest number. These releases do not come early with `EDFLEAD`.

### Deadline-monotonic priorities

With `EDF_DM` at 1 and `EDFCTRL` bit 3 set, the unit orders the slots by their relative
deadline, the lowest slot first among equals, as Escapement's hard kernel does built with
`DEADLINE_MONOTONIC_SCHEDULING`: there a task created earlier keeps the higher priority
among equal deadlines. An event-driven task then has no server, and runs at most once in
each of its relative deadlines.

What the comparators read is a key, a register per slot written at the release: the
absolute deadline, or the relative one in this mode. The choice between the two is so
made before the selection, which is on the critical path. Without `EDF_DM` the key is the
absolute deadline itself, and its registers are not built.

The kernel of `sw/edf` sets the mode when built with `EDF_DM`, as it creates an
event-driven task already, which may be released before the start. Escapement's kernel on
Xh3edf takes it since 2026-12-31.

### The registers

The unit's registers are custom machine-mode CSRs from 0xbc0 to 0xbcf, with the four
budget registers at 0xbd4 to 0xbd7 and, with `EDF_MK`, the three of the (m,k)-firm
slots at 0xbd8 to 0xbda (`hazard3_csr_addr.vh`). The
[Xh3edf reference](xh3edf.md) describes each: `EDFCTRL`, `EDFTIME`, `EDFSEL`,
`EDFARR`, `EDFPER`, `EDFDL`, `EDFABS`, `EDFCFG`, `EDFOVR`, `EDFNEXT`, `EDFDONE`,
`EDFREL`, `EDFLEAD`, `EDFPHASE`, `EDFSTART`, `EDFBUD`, `EDFUSED`, `EDFMAX`, `EDFRUN`,
`EDFMK`, `EDFOPT`, `EDFSRV`, and `MWINDOWS` for the register windows. It also lists the
configurations the build refuses.

Three behaviours are worth knowing before reading the kernel:

- Writing `EDFSEL` with a number of `EDF_SLOTS` or more selects no slot: writes to
  the slot registers are then ignored, and they read 0. `EDFREL` ignores such a
  number.
- A debugger reading `EDFNEXT` claims nothing.
- `EDFOVR` is cleared by writing 1, with `csrw`: `csrs` and `csrc` write back bits they
  read, and clear those too.

### Differences from Escapement's kernel

- **Equal deadlines.** Escapement inserts a task in its ready queue ahead of tasks
  with the same deadline (`<=` in `ReadyQueueInsertTestKey`, in all three kernels), so
  a task arriving with the running task's deadline preempts it. Under
  deadline-monotonic scheduling it compares priorities, all different, as the unit does by the
  slots' numbers ([above](#deadline-monotonic-priorities)). Under EDF the kernel of
  `sw/edf` does as Escapement: it sets `EDFCTRL` bit 1, and an equal deadline preempts.
  Both rules are valid EDF: a feasible task set meets every deadline under either. The
  strict rule saves a switch and a stack level on a tie, and building with
  `EDF_TIES_STRICT` gives it. Escapement tried it (issue #198, pull request #199) and
  kept `<=`: an event-driven task's deadline, from the server, often equals a periodic
  task's, and under the strict rule it waited for that task to end. Its endurance test
  with a firm task saw wakes up to 1.1 ms late, against 100 us with `<=`.
- **Overruns.** Handled as Escapement handles them (`EscapementHard.h`, "OVERRUNS"),
  with one difference: the hook runs a few cycles after the arrival rather than in the
  same pass of the timer interrupt, so two overruns of one task within those cycles
  count as one.
- **Event-driven tasks.** An instance always runs from the task's start, as in
  Escapement: `OSSuspendSynchronousTask` ends the instance and drops its stack
  (`EscapementHard.c`, `ServeSuspendRequest`). Their deadlines are Escapement's, by the
  same formula, but releases made at the same moment are served in another order, and
  the server being shared, their deadlines are swapped. Of ready tasks of one deadline,
  Escapement runs the last to arrive and, of those that arrive together, the one created
  first; the unit claims the lowest slot, which with ties on each higher one preempts in
  turn, so that the highest runs first.
- **Period.** It must be below 2^31 ticks, about 36 minutes at one tick per
  microsecond. Escapement allows up to 2^46.
- **Number of tasks.** A fixed number of slots. Escapement allocates tasks as long as
  memory lasts.

## Register windows

The windows are in `hazard3_core.v`, under `REGFILE_WINDOWS`.

On `tb-edfw` and the SoC the register file holds 16 windows of 32 registers. Once
software sets `MWINDOWS`, every trap entry moves to the next window and every `mret`
moves back. A handler finds registers of its own, and the interrupted code finds its
own untouched on return. `sp`, `gp` and `tp` are shared by all windows: there is one
stack, and `gp` and `tp` are global.

Instructions already in the last pipeline stages keep the window they started in:
their result is written there, and forwarded only to instructions of the same window.
Traps must not nest more than 15 deep.

`MWINDOWS` is off at reset, so software written for a single register file runs
unchanged. Escapement's own RISC-V port does not work with windows on: its context
switch saves, from inside a handler, the registers of the interrupted task
(`SAVE_CALLER` in `_OSContextSwapHandler`). With windows on, those registers are in
the window below, out of the handler's reach. With windows forced on from reset,
`LatencyPico2` of Escapement v0.2.0-rc1 reported latencies of millions of cycles: the
idle task's registers were overwritten and it stopped timestamping.

Two more bits of `MWINDOWS` serve U-mode: KEEP, and a sticky overflow bit
([umode.md](umode.md), "The core").

## The kernel

`sw/edf/` is the test kernel: it checks the unit and measures it. Its periodic tasks
take the calls of Escapement's hard kernel (`kernel.h`): `OSCreateTask`, `OSEndTask`,
`OSStartMultitasking`, `_OSIdleHook`, and the overruns, `OSSetOverrunHook`,
`OSGetOverruns` and `OSGetTaskOverruns`. It adds `OSCreateEventTask` and `OSReleaseTask`
for event-driven tasks, and the budget calls ([Budgets](#budgets)). Escapement's
`LatencyPico2.c`, which uses only these and `OSInitializeSystemClocks`, empty here,
builds against it unchanged.

- `OSCreateTask` fills a slot. A task created after the start arrives on the next
  tick.
- `OSStartMultitasking` sets the interrupt priorities, releases the periodic tasks 20
  ticks later and runs the idle loop.
- `OSEndTask` is a `return`, so it must be called from the task's own function. In
  Escapement it does not return.

**The handler** (`edf_a.S`) is Escapement's external-interrupt handler with the claim
in place of `_OSIOHandler`. It saves the caller-saved registers, `mepc`, `mstatus` and
`meicontext`, reads `meinext` to set the level, claims a slot and calls its task with
interrupts on. When the task returns, the handler writes `EDFDONE` and claims again,
so a task that now preempts the one below starts without leaving and re-entering the
handler.

With windows (`EDF_WINDOWS`), the handler saves no general register. It keeps `mepc`,
`mstatus` and `meicontext` in its own `s0` to `s2`, which the tasks it calls
preserve, rather than on the stack.

**A device's interrupt** (`EDF_DEVICES`). Without it the handler takes the
scheduler's lines alone. With it, a line below 64 calls the short handler
`OSSetDeviceHandler` gave it, in M-mode with interrupts off, at priority 15. The
handler clears its device's interrupt and releases an event-driven task, which then
runs under the scheduler with its server's deadline, as Escapement's handlers signal
a task. On the SoC, from the write that raises a pin to the first instruction of the
task its edge releases: 84 cycles, 64 with windows (`DeviceTask`, 2026-12-17). The
test before the claim costs three instructions, so the option is off by default.

**The timer interrupt's handler** deals with overruns. For each bit of `EDFOVR` it
clears the bit, counts the overrun, and calls the hook with the task's argument.
Without a hook, or unless the hook returns `OS_OVERRUN_CONTINUE`, it stops the system,
as Escapement does: interrupts stay off and it loops for ever. The tasks run with
interrupts on, so the handler preempts any of them.

**Masking.** The kernel masks interrupts around each use of a slot's registers
(`EDFSEL`, then the registers it addresses), because a task that preempts could
change `EDFSEL` in between. [ideas.md](ideas.md), "Masking less", weighs how to avoid
it.

**Not implemented:** the power-aware kernel, Escapement's API of events
(`OSCreateSynchronousTask`, `OSCreateEventDescriptor`; `OSCreateEventTask` and
`OSReleaseTask` take their place), deleting a task, the
second core, and the FIFO queues and buffers. A device's line needs `EDF_DEVICES`. The
kernel hands out slots with a counter and frees none.

An application takes Escapement's own kernel on this core, still experimental, which
has the hard kernel's API, its events, queues and buffers, or the soft one's with
`FIRM=1`, under EDF or deadline-monotonic priorities. Its live tasks are for EDF alone,
and `FIRM=1` refuses them, the budgets, the early release and U-mode
([architecture.md](architecture.md#three-ways-to-run-escapement)). This one stays to test
the unit, and for what that one does not take: strict ties and event-driven tasks in
U-mode.
[sw/edf/README.md](../sw/edf/README.md) lists the API, the build options and the images.

## Early release

The core knows every periodic arrival in advance, so it can enter the handler before
the arrival. With `EDFLEAD` set to *k*, a periodic task is released *k* ticks before
it arrives; its deadline still counts from the arrival. The handler takes the
interrupt, claims the slot, then waits until `EDFTIME` reaches `EDFSTART` before
calling the task (`EDF_LEAD` in `sw/edf`).

The task starts on its arrival tick, with the entry cost already paid. The preempted
task still loses the same time, only a little earlier. The handler waits with
interrupts on, so a task with an earlier deadline that arrives meanwhile still
preempts it.

`EDFPHASE` gives the cycles since the last tick. `sw/edf/LatencyTick.c` uses it to
time a task from the exact tick of its arrival. Escapement's `LatencyPico2` measures
from the idle loop's last timestamp instead; with an early release the idle loop is
interrupted before the arrival, so that reference comes too early.

## Budgets

An overrun is seen at the next arrival, up to a period late, and an event-driven task
never overruns. A budget catches an instance that runs too long while it runs: with
`EDF_BUDGET_BITS` above 0, 24 by default, each slot has a budget of cycles
(`EDFBUD`), and the unit counts the cycles its instance runs.

A cycle counts for the task on top when three things hold:

- the core's level of traps equals the depth of the stack. The unit counts trap
  entries less `mret`s itself; the windows' pointer would not do, as it moves only
  with `MWINDOWS` set, nor `meicontext`, which the timer interrupt does not touch. So
  the entry of a task that preempts, before its claim, and its exit, after its
  `EDFDONE`, count for neither task, nor does the overrun handler or an exception;
- the task's arrival has come (`EDFSTART`, registered), so that the wait of an early
  release does not count;
- the core is not halted by the debugger.

What remains is the handler's own few instructions between the claim and the call of
the task, and between its return and `EDFDONE`, which count as the task's: a constant
number of cycles. So do the few cycles the core takes to fetch again after the `mret`
back into a preempted task: about 4 per preemption in `CheckBudget`, more if the
interrupt cut an instruction of several cycles, which runs again. Unlike Escapement,
whose `WCET` measure takes in the interrupts of peripherals, this is the task's own
execution.

Only the task on top counts, in a counter of its own: a claim saves it into the
preempted slot's, an `EDFDONE` restores it from there. The budget is loaded at the
claim, so a change to `EDFBUD` takes effect at the next instance.

The first cycle counted past the budget sets the slot's bit in `EDFOVR[31:16]`, once
per instance, and raises `mip.MTIP` as an overrun does. The hook runs:

- a few cycles later, those of the task until the core takes the interrupt;
- later if a task that preempts is claimed first, as the scheduler's lines come before
  the timer;
- not at all while the task keeps interrupts off, a case left to the SoC's watchdog.

A budget of 0 sets no bit, and the cycles are still counted. At `EDFDONE` the count
goes to `EDFMAX` if it is higher: the longest instance, which Escapement measures in
software with `WCET=1`. The counts saturate at 2^24 − 1 cycles, 0.9 s at the SoC's
18.75 MHz and 112 ms at 150 MHz: a count at that value means at least that.

In `sw/edf`:

| Call | Does |
|---|---|
| `OSSetBudget(slot, ticks)` | sets a budget, from the next instance; refuses one longer than the counts hold |
| `OSSetBudgetHook(hook)` | sets the hook, which by default lets the task go on, unlike an overrun's |
| `OSGetBudgetOverruns()` | the instances that ran past their budget |
| `OSGetMaxCycles(slot)` | the longest instance that ended |
| `OSGetTaskCycles(slot)` | the cycles of the slot's instance under way, or its last |
| `OSGetCycles()` | the cycles of the calling task so far |

In the hook, use `OSGetTaskCycles` with the task's slot, as a task that preempts may
be on top by then. `OSCreateTask` keeps the signature of Escapement's hard kernel,
which has no budget. The timer interrupt's handler takes the budgets' bits before the
overruns'.

The unit sets its level of traps to 0 when `EDFCTRL` is written, which the kernel does
outside any trap, so that a trap left without `mret` cannot stop the counting for
good.

Not done: stopping an M-mode instance that runs past its budget. Each level has its
own window, but the task and its handler share one, and `sp` is shared by all: the
handler would need its `sp` saved for each level. A U-mode task is ended at its
budget ([umode.md](umode.md)).

## Verification

`tools/check_edf.py` replays the trace of a task set (`sw/edf/CheckEDF.c`) against
its own model of EDF and of the total bandwidth server, to the cycle.
`tools/check_overrun.py`, `tools/check_budget.py` and `tools/check_umode.py` check
overruns, budgets and U-mode. `tools/edf_mutants.sh` injects 62 faults into the unit
and the windows, one at a time, and fails unless a check catches each.
`sim/unit/tb_edf_halt.v` checks the unit under a debugger's halt,
`sim/unit/tb_edf_clear.v` the bit of `EDFCFG` that clears a slot's releases,
`sim/unit/tb_edf_dm.v` the deadline-monotonic priorities, and `sim/unit/tb_edf_mk.v` the
(m,k)-firm slots ([mk-firm.md](mk-firm.md)).

[verification.md](verification.md) describes each check, what it covers, what it
misses, and what the checks missed at first.

## Cost

On an ECP5 LFE5U-85F, speed grade 6, the core alone, three placements:

| Core | Max frequency (MHz) | Logic cells | Flip-flops | Block RAMs |
|---|---|---:|---:|---:|
| Hazard3 as on the RP2350 | 20.12, 19.91, 20.67 | 12,818 | 1,872 | 0 |
| with Xh3edf, 8 slots | 15.80, 16.15, 15.65 | 21,903 | 3,336 | 0 |
| with Xh3edf and 16 windows | 16.44, 16.33, 16.31 | 22,070 | 3,352 | 2 |

On 2026-12-13, before its budgets, Xh3edf added about 9,100 logic cells and 1,500
flip-flops, and lowered the maximum frequency by 20 % on the mean of three seeds. The 16
windows take two block RAMs and little logic. [results.md](results.md#cost) has the
method, where the frequency goes, and the changes that later took the whole two-core SoC
to about 22 MHz.

## Measured

On the bench (`sim/rp2350`), from a task's arrival to its first instruction:

| Kernel and core | Cycles |
|---|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF in software | 480.9 |
| no kernel: the task is the alarm's handler | 37.7 |
| Xh3edf | 43.9 |
| Xh3edf and windows | 22.0 |
| Xh3edf, windows, released a tick early | 8.3 |

[results.md](results.md#latency) has the ranges, the two ways of measuring, and how
the figures move with where the code sits in memory.

## On a board

`fpga/` puts the core of `tb-edfw`, twice, on a ULX3S 85F at 18.75 MHz, with 64 KiB of
SRAM, Hazard3's debug module, a UART, two I2C controllers, a timer and a watchdog
with the RP2350's registers. There a tick is 150 cycles, 8 us.

On the board `LatencyEDFW` gave 23.0 cycles, every instance 23, as the SoC's
simulation does; the scheduler's checks passed, and so did an hour of the endurance
test. [fpga/README.md](../fpga/README.md) describes the SoC, and
[results.md](results.md#on-the-board) gives every figure from the board.
