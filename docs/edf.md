# Xh3edf: the core schedules the tasks

This implements idea 2 of `docs/beyond.md` (started 2026-12-12). The core runs an
earliest-deadline-first (EDF) scheduler: it releases the tasks, picks the one to run,
and preempts. Each task runs as the handler of an interrupt the core raises.

## Why a task can be a handler

In Escapement, tasks nest like interrupt handlers. All tasks share one stack, and each task
instance runs to completion: a preempted task waits under the one that preempted it
until that one ends (`docs/beyond.md`, "What the code says"). An interrupt controller
with preemption levels nests its handlers the same way.

So a task can be a handler. The kernel's ready queue, arrival queue, timer driver and
context switch then shrink to one rule in hardware: run the ready task with the
earliest deadline, if it is earlier than the running task's.

## The unit

`hazard3/hdl/hazard3_edf.v`, instantiated in `hazard3_csr.v` under `EXTENSION_XH3EDF`.

- **Slots.** `EDF_SLOTS` slots (8 on the bench), one per task. A slot holds the
  task's next arrival, its period (0 for an event-driven task), its relative deadline
  and, once released, its absolute deadline. Three flags: periodic, ready, and active
  (released and not yet ended).
- **Time.** A 32-bit counter of ticks, one tick every `EDFCTRL[31:16] + 1` cycles (150
  on the bench, a microsecond at 150 MHz). Comparisons are wrap-safe as long as no two
  times compared are 2^31 ticks apart, so Escapement's handling of the 2^30 wrap
  (`_OSTimerIsOverflow`, alarm 1) has no counterpart here. The time stops while the
  debugger halts the core, as `dcsr.stoptime`, which Hazard3 reads as 1, says: the
  tick and the cycles toward it (`EDFPHASE`) both hold, so the time goes on at the
  cycle where it stopped, and no release comes and no slot overruns for the halt. Each
  core's unit stops with its own core, while TIMER0 stops when either is halted: after
  a halt of one core, the two cores' `EDFTIME` differ by its length. A single step runs
  the time for the cycles of its instruction. Until 2026-12-16 the time ran on: each
  halt on the board overran the periodic slots, one count each (below).
- **Releases.** Every cycle, each slot compares its arrival with the time (plus
  `EDFLEAD`, see "Early release"). On arrival, a periodic slot becomes ready and active, its absolute deadline
  is the arrival plus the relative deadline, and its next arrival moves one period on.
  Software releases an event-driven slot by writing its number to `EDFREL`.
- **Event-driven tasks.** As in Escapement, a total bandwidth server gives their
  deadlines: the later of the release and the last deadline the server gave, plus the
  slot's relative deadline, which plays Escapement's workload (the task's execution
  time over the share of the processor left to event-driven tasks). The server's last
  deadline is one register shared by all slots, kept from falling behind the time. A
  release that comes before the slot's previous deadline waits for it, and is then
  made by the unit. One that finds the slot active, or a release already waiting, is
  kept and releases the slot when its instance ends, as Escapement's
  `OSScheduleSuspendedTask` leaves its `SIGNAL` marker for a task not suspended; a
  second one is lost, as a second signal is. Escapement keeps that marker per event,
  which several tasks may wait on; the unit keeps it per slot, the same only with one
  task per event. `EDFREL` ignores a periodic slot. The unit
  makes one such release a cycle: that of `EDFREL` or `EDFDONE` first, then the waiting
  slot of lowest number. These releases do not come early with `EDFLEAD`.
- **Overruns.** If a periodic task is still active when its next instance arrives, the
  task overruns, as in Escapement: the unit sets the slot's bit in `EDFOVR` and skips
  that release, so the task is next released one period later. The instance under way
  keeps its deadline. While a bit of `EDFOVR` is set, the unit raises the core's timer
  interrupt (`mip.MTIP`), whose handler calls the kernel's overrun hook.
- **Selection.** Among the ready slots, the one with the earliest deadline; the lowest
  slot number wins a tie. It is computed over all slots and registered, so it is one
  cycle old.
- **Stack of running tasks.** Up to 16 levels deep, with the running task on top. With
  16 register windows the limit is 13, so that the code under the tasks keeps its
  window, and the overrun handler and an exception still have one each.
- **Request.** With d tasks on the stack, the unit raises line d (external interrupt
  `EDF_IRQ_BASE + d`, 64 + d on the bench, at Xh3irq priority d). It raises it when the
  selected slot's deadline is earlier than the running task's, or equal if `EDFCTRL`
  bit 1 is set. With no task running, any ready slot raises it. The handler of line d
  runs at level d + 1: line d + 1 can preempt it, lower lines cannot.
- **Claim and end.** Reading `EDFNEXT` pushes the selected slot, if it still preempts,
  and returns its number, or bit 31 if nothing preempts. Writing `EDFDONE` pops the
  task on top and ends its instance.

Writing `EDFSEL` with a number of `EDF_SLOTS` or more selects no slot: writes to the
slot registers are then ignored, and they read 0. `EDFREL` ignores such a number. A
debugger reading `EDFNEXT` claims nothing.

The CSRs are custom machine-mode registers from 0xbc0 (`hazard3_csr_addr.vh`):

| CSR | Address | Meaning |
|---|---|---|
| `EDFCTRL` | 0xbc0 | bit 0: enable; bit 1: equal deadlines preempt; bit 2: U-mode may read `EDFTIME`, `EDFPHASE` and `EDFRUN` (docs/umode.md); bits 31:16: cycles per tick, minus one |
| `EDFTIME` | 0xbc1 | the time, in ticks |
| `EDFSEL` | 0xbc2 | the slot that the next five registers address |
| `EDFARR` | 0xbc3 | its next arrival |
| `EDFPER` | 0xbc4 | its period, 0 for an event-driven task |
| `EDFDL` | 0xbc5 | its relative deadline |
| `EDFABS` | 0xbc6 | its absolute deadline (read only) |
| `EDFCFG` | 0xbc7 | bit 0: periodic; read only: bit 1 ready, bit 2 active, bit 3 a release waiting, bit 4 a release kept |
| `EDFOVR` | 0xbc8 | one overrun bit per slot, raising `mip.MTIP`; write 1 to clear, with `csrw`: `csrs` and `csrc` write back the bits they read, and clear them |
| `EDFNEXT` | 0xbc9 | read: claim the slot that preempts, bit 31 if none |
| `EDFDONE` | 0xbca | write: end the task on top; read: the stack depth, and the slot on top in bits 11:8 |
| `EDFREL` | 0xbcb | write: release this event-driven slot, `csrrs` and `csrrc` taking their operand as `csrrw` does; read: the time, so that `csrrw` gives the time of the release |
| `MWINDOWS` | 0xbcc | bit 0: traps switch register windows; off at reset. Bit 1, KEEP: the next `mret` moves no window, no level and no Xh3irq context; any trap's entry clears it. Bit 2: the windows' pointer wrapped; a write of 0 clears it (docs/umode.md) |
| `EDFLEAD` | 0xbcd | how many ticks early periodic tasks are released |
| `EDFPHASE` | 0xbce | cycles since the last tick (read only) |
| `EDFSTART` | 0xbcf | the arrival of the task on top, or the release of an event-driven one (read only) |
| `EDFBUD` | 0xbd4 | the budget of `EDFSEL`'s slot, in cycles; 0 for none |
| `EDFUSED` | 0xbd5 | its cycles in the instance under way, or the last (read only) |
| `EDFMAX` | 0xbd6 | the most cycles of its instances that ended; write to set it |
| `EDFRUN` | 0xbd7 | the cycles of the task on top so far (read only) |

0xbc0 to 0xbcf being full, the four registers of the budgets (below) come after
`PMPCFGM0` at 0xbd0 and the reserved 0xbd1. `EDFOVR` holds their bits in 31:16.

The build stops with an error if Xh3edf is configured without Xh3irq, with fewer than
16 interrupt lines from `EDF_IRQ_BASE`, with fewer than 4 priority bits, with
`EDF_SLOTS` outside 1 to 16, or with 2 or 3 register windows (no level left for tasks).

### Differences from Escapement's kernel

- **Equal deadlines.** Escapement inserts a task in its ready queue ahead of tasks
  with the same deadline (`<=` in `ReadyQueueInsertTestKey`, in all three kernels), so
  a task arriving with the running task's deadline preempts it. Under DM it compares
  with `<`. The kernel of `sw/edf` does the same: it sets `EDFCTRL` bit 1, and an
  equal deadline preempts. Both rules are valid EDF: a feasible task set meets every
  deadline under either. The strict rule saves a switch and a stack level on a tie, and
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
  the server being shared, their deadlines are swapped. Between ready tasks of equal
  deadlines, Escapement runs the last to arrive, the unit the lowest slot.
- **Period.** It must be below 2^31 ticks, about 36 minutes at one tick per
  microsecond. Escapement allows up to 2^46.
- **Number of tasks.** A fixed number of slots. Escapement allocates tasks as long as
  memory lasts.

## Register windows

This implements idea 1 of `docs/beyond.md`, in `hazard3_core.v` under
`REGFILE_WINDOWS`.

On `tb-edfw` the register file holds 16 windows of 32 registers. Once software sets `MWINDOWS`,
every trap entry moves to the next window and every `mret` moves back. A handler finds
registers of its own, and the interrupted code finds its own untouched on return.
`sp`, `gp` and `tp` are shared by all windows: there is one stack, and `gp` and `tp`
are global. Instructions
already in the last pipeline stages keep the window they started in: their result is
written there, and forwarded only to instructions of the same window. Traps must not
nest more than 15 deep.

`MWINDOWS` is off at reset, so software written for a single register file runs
unchanged. Escapement's RISC-V port does not work with windows on: its context switch
saves, from inside a handler, the registers of the interrupted task (`SAVE_CALLER` in
`_OSContextSwapHandler`). With windows on, those registers are in the window below,
out of the handler's reach. On 2026-12-13, with windows forced on from reset,
`LatencyPico2` of v0.2.0-rc1 reported latencies of millions of cycles: the idle task's
registers were overwritten and it stopped timestamping.

## The kernel

`sw/edf/` implements the part of Escapement's API that periodic tasks of the hard kernel
use (`Escapement.h`: `OSCreateTask`, `OSEndTask`, `OSStartMultitasking`,
`_OSIdleHook`, and the overruns: `OSSetOverrunHook`, `OSGetOverruns`,
`OSGetTaskOverruns`), plus `OSCreateEventTask` and `OSReleaseTask` for event-driven
tasks.
`OSCreateTask` fills a slot. `OSStartMultitasking` sets the interrupt priorities,
releases the periodic tasks 20 ticks later and runs the idle loop. A task created after
the start arrives on the next tick. `OSEndTask` is a `return`, so it must be called
from the task's own function.

The handler (`edf_a.S`) is Escapement's external-interrupt handler with the claim in
place of `_OSIOHandler`. It saves the caller-saved registers, `mepc`, `mstatus` and
`meicontext`, reads `meinext` to set the level, claims a slot and calls its task with
interrupts on. When the task returns, the handler writes `EDFDONE` and claims again, so
a task that now preempts the one below starts without leaving and re-entering the
handler. With windows (`EDF_WINDOWS`), the handler saves only `mepc`, `mstatus` and
`meicontext`.

The timer interrupt's handler deals with overruns. For each bit of `EDFOVR` it clears
the bit, counts the overrun, and calls the hook with the task's argument. Without a
hook, or unless the hook returns `OS_OVERRUN_CONTINUE`, it stops the system, as
Escapement does: interrupts stay off and it loops for ever. The tasks run with
interrupts on, so the handler preempts any of them.

Not implemented: the (m,k)-firm and power-aware kernels, Escapement's API of events
(`OSCreateSynchronousTask`, `OSCreateEventDescriptor`; `OSCreateEventTask` and
`OSReleaseTask` take their place), creating and deleting tasks while running,
deadline-monotonic scheduling, the second core, and the FIFO queues and buffers.
`OSEndTask` returns from the task, where Escapement's does not return.

## Early release

This implements idea 3 of `docs/beyond.md`. The core knows every periodic arrival in advance, so it can
enter the handler before the arrival. With `EDFLEAD` set to k, a periodic task is
released k ticks before it arrives; its deadline still counts from the arrival. The
handler takes the interrupt, claims the slot, then waits until `EDFTIME` reaches
`EDFSTART` before calling the task (`EDF_LEAD` in `sw/edf`). The task starts on its
arrival tick, with the entry cost already paid. The preempted task still loses the same
time, only a little earlier. The handler waits with interrupts on, so a task with an earlier
deadline that arrives meanwhile still preempts it.

`EDFPHASE` gives the cycles since the last tick. `sw/edf/LatencyTick.c` uses it to time
a task from the exact tick of its arrival. `LatencyPico2` measures from the idle loop's
last timestamp instead; with an early release the idle loop is interrupted before the
arrival, so that reference comes too early.

## Budgets

An overrun is seen at the next arrival, up to a period late, and an event-driven task
never overruns. A budget catches an instance that runs too long while it runs: with
`EDF_BUDGET_BITS` above 0, 24 by default, each slot has a budget of cycles (`EDFBUD`),
and the unit counts the cycles its instance runs.

A cycle counts for the task on top when three things hold:

- the core's level of traps equals the depth of the stack. The unit counts trap
  entries less `mret`s itself; the windows' pointer moves only with `MWINDOWS` set, and
  `meicontext` is not touched by the timer interrupt. So the entry of a task that
  preempts, before its claim, and its exit, after its `EDFDONE`, count for neither
  task, nor does the overrun handler or an exception;
- the task's arrival has come (`EDFSTART`, registered), so that the wait of an early
  release does not count;
- the core is not halted by the debugger.

What remains is the handler's own few instructions between the claim and the call of
the task, and between its return and `EDFDONE`, which count as the task's: some
constant number of cycles. So do the few cycles the core takes to fetch again after
the `mret` back into a preempted task: about 4 a preemption in `CheckBudget`, more if
the interrupt cut an instruction of several cycles, which runs again. Unlike Escapement, whose `WCET` measure takes in the interrupts of
peripherals, this is the task's own execution.

Only the task on top counts, in a counter of its own: a claim saves it into the
preempted slot's, an `EDFDONE` restores it from there. The budget is loaded at the
claim, so a change to `EDFBUD` takes effect at the next instance. The first cycle
counted past the budget sets the slot's bit in `EDFOVR[31:16]`, once an instance, and
raises `mip.MTIP` as an overrun does. The hook runs a few cycles later, those of the
task until the core takes the interrupt; later if a task that preempts is claimed
first, as the scheduler's lines come before the timer; and not at all while the task
keeps the interrupts off, a case left to the SoC's watchdog. A budget of 0 sets no
bit, and the cycles are still counted. At `EDFDONE` the count goes to `EDFMAX` if it is
higher: the longest instance, which Escapement measures in software with `WCET=1`.
The counts saturate at 2^24 - 1 cycles, 0.9 s at the SoC's 18.75 MHz and 112 ms at 150
MHz: a count at that value means at least that.

In `sw/edf`, `OSSetBudget(slot, ticks)` sets a budget, `OSSetBudgetHook` the hook,
which by default lets the task go on, unlike an overrun's; `OSGetBudgetOverruns`,
`OSGetMaxCycles(slot)`, `OSGetTaskCycles(slot)` and `OSGetCycles()` read the counts:
in the hook, `OSGetTaskCycles` with the task's slot, as a task that preempts may be on
top. `OSSetBudget` refuses a budget longer than the counts hold. `OSCreateTask` keeps the
signature of Escapement's hard kernel, which has no budget. The timer interrupt's
handler takes the budgets' bits before the overruns'.

The unit sets its level of traps to 0 when `EDFCTRL` is written, which the kernel does
outside any trap, so that a trap left without `mret` cannot stop the counting for good.

The counting stopped while the debugger halts the core, like the time, is checked by
`sim/unit/tb_edf_halt.v`, which drives the unit's `halted` itself since `sim/rp2350`'s
bench has no debug module, and on the board (`fpga/BOARD-CHECKS.md`). Not checked by
any run: the counts saturating, which 24 bits do not reach in `CheckBudget`. Not done: stopping the instance that runs past its budget. Each level has its own
window, but the task and its handler share one, and `sp` is shared by all: the handler
would need its `sp` saved for each level.

## Verification

`sw/edf/CheckEDF.c` runs six periodic tasks with deadlines no longer than their
periods. Their densities (execution time over deadline) sum to 0.99. A seventh,
event-driven task is released by the task with the shortest period.
Each task logs when it starts and ends. `tools/check_edf.py` replays the log against
EDF, to the cycle, and checks that:

- every start is the earliest-deadline instance released by then, and its deadline is
  strictly earlier than that of the task it preempts (or equal, when ties preempt);
- every deadline the unit gives, which each task logs as it starts, is the one the
  checker's own model of EDF and of the total bandwidth server gives: the checker
  decides for itself whether an event-driven release goes at once, waits, is kept or
  is lost, and checks that the unit finds the slot active exactly when its model has
  an instance not ended;
- every end is the task on top, before its deadline;
- an instance due to run starts within 120 cycles of becoming due: its arrival, or the
  end of the task that held it back;
- every instance whose deadline has passed has ended, and no overrun occurred.

The checker reads the kernel's settings (`CheckConfig`: the early release, the tie
rule) from the image. `CheckTies` runs two tasks whose deadlines become equal while
one of them runs: it must be preempted, and with `EDF_TIES_STRICT`
(`CheckTiesStrict`) it must not be. In `CheckEDF` a task releases an event-driven task
twice as it ends: the second release finds it active and is kept, and is all that
releases its next instance. `CheckTBS` runs two event-driven tasks released
more often than their workloads allow, so that the server's last deadline runs ahead
of the time and releases wait, are kept or are lost; `CheckTBSWL` runs it with windows and
releases a tick early, which an event-driven task must not wait for.

`sw/edf/CheckOverrun.c` makes a task overrun on purpose: its second instance runs for
two and a half periods. `tools/check_overrun.py` checks that each of the two arrivals
it spans counts an overrun and calls the hook with the task's argument, that the next
instance arrives one period after the last skipped release, and that the long
instance keeps its arrival, so its deadline. `CheckOverrunStop`, whose hook returns
`OS_OVERRUN_STOP`, must stop at the first overrun.

`sw/edf/CheckBudget.c` checks the budgets, with `tools/check_budget.py`. Task 0 runs
the same loop at each instance and is preempted 6 or 7 times: its count must stay the
same within 8 cycles, and 4 more for each preemption more. Task 1, which nothing
preempts, must count its own cycles from its first instruction to its last, plus the
handler's few, which with `EDF_LEAD` leaves out the wait for the arrival. Tasks 2 and 3
run past their budgets: the hook must be called once for each such instance, its count
past the budget by 1 to 11 cycles, and task 2's budget changed during an instance must
apply from the next. `OSGetMaxCycles` must give the longest instance.

The idle loop also loads 25 registers with known values (the 16 caller-saved ones, `s0`
and `s4` to `s11`) and checks them forever. If a handler or a task returns with one of them
changed, the loop records which one in `RegisterFault` and stops. The loop cannot see `gp` and
`tp`, which no handler writes, nor the registers of preempted tasks.

`tools/edf_mutants.sh` injects one fault at a time into the unit and the windows, and
fails unless the check catches every one. Three of them take `halted` out of the tick,
of the cycles toward it and of the budget's count, and `sim/unit/tb_edf_halt.v` catches
each (2026-12-16).

Results on 2026-12-14, on the code as committed, ties preempting but in `CheckTiesStrict`:

| Image | Bench | Starts | Longest start after due | Register checks |
|---|---|---:|---:|---:|
| `CheckEDF` | `tb-edf` | 993 | 54 cycles | 31,588 |
| `CheckEDFW`, windows | `tb-edfw` | 993 | 55 cycles | 31,683 |
| `CheckEDFWL`, windows, released a tick early | `tb-edfw` | 993 | 58 cycles | 31,356 |
| `CheckTies` | `tb-edf` | 261 | 53 cycles | 11,714 |
| `CheckTiesStrict`, ties strict | `tb-edf` | 260 | 53 cycles | 11,771 |
| `CheckTBS` | `tb-edf` | 1,093 | 53 cycles | 53,786 |
| `CheckTBSWL`, windows, released a tick early | `tb-edfw` | 1,093 | 57 cycles | 52,709 |

All passed, with no register changed. The `CheckEDF` runs cover two hyperperiods; of
their event-driven releases 217 went at once and 217 were kept, each of which, at the
end of the instance, waited for the last deadline. The `CheckTBS` runs fill the trace,
4,096 events over 58,000 ticks: 2 releases went at once, 214 waited for the previous
deadline, 213 were kept and 602 were lost behind one kept.
`CheckOverrun` passed on `tb-edf` and, with windows (`CheckOverrunW`), on `tb-edfw`;
`CheckOverrunStop` stopped at the first overrun, as it must.

`CheckBudget` passed on `tb-edf`, `CheckBudgetW` on `tb-edfw` and on `soc_sim` (125
cycles a tick), and `CheckBudgetWL` on `tb-edfw` (2026-12-14). On the bench, task 0
counted 45,040 to 45,052 cycles over its four instances, and task 1 its own cycles
plus 0 to 5. The hook read 3 or 4 cycles past the 1,500, 15,000 and 3,000 of the
budgets. The images of the latencies built before the budgets gave the same cycles
on the core with them: 41.0 and 40.5.

All thirteen were caught (2026-12-13; `tie` and `strict` again on 2026-12-14, on the
images of the tie rule swapped):

| Mutant | Fault | Image | Caught by |
|---|---|---|---|
| `latest` | the selection picks the latest deadline | `CheckEDF` | a start 185 cycles after it became due |
| `tie` | an equal deadline preempts, ties strict | `CheckTiesStrict` | a preemption between equal deadlines |
| `strict` | an equal deadline never preempts, ties preempting | `CheckTies` | an instance due and not started 3 ticks later |
| `deadline` | the absolute deadline counted from the period | `CheckEDF` | a deadline other than the checker's, at the first start |
| `reclaim` | a claim leaves its slot ready | `CheckEDF` | a start with no instance released |
| `nopush` | a trap does not move the register window | `CheckEDFW` | an end of a task not on top |
| `nocount` | an overrun sets no bit of `EDFOVR` | `CheckOverrun` | no call of the hook |
| `noskip` | an overrun does not move the next arrival on | `CheckOverrun` | the hook called 1,510 times, not 2 |
| `nomtip` | `EDFOVR` does not raise the timer interrupt | `CheckOverrun` | no call of the hook |
| `notbs` | an event-driven deadline counted from the time alone | `CheckTBS` | a deadline of 463, not 580 |
| `nowait` | a release before the slot's last deadline goes at once | `CheckTBS` | a start with no instance released |
| `nokeep` | a release that finds the task active is lost, not kept | `CheckEDF` | an instance due and not started 3 ticks later |
| `evstart` | `EDFSTART` gives an event-driven task the start of its deadline | `CheckTBSWL` | an instance due and not started 3 ticks later |

The six of the budgets were caught too, on 2026-12-14:

| Mutant | Fault | Image | Caught by |
|---|---|---|---|
| `nolevel` | a cycle counts whatever the level of traps | `CheckBudget` | task 0 counted 45,317 to 45,434 cycles |
| `nostarted` | the wait of an early release counts | `CheckBudgetWL` | task 1 counted 136 to 140 cycles more than its own |
| `nospent` | the bit set again at each cycle past the budget | `CheckBudget` | the hook called without end, no instance done |
| `budget0` | a budget of 0 sets the bit | `CheckBudget` | the hook called for tasks 1 and 0, 99 times |
| `nobmtip` | a budget's bit does not raise the timer interrupt | `CheckBudget` | no call of the hook |
| `norestore` | `EDFDONE` does not give back the preempted task's count | `CheckBudget` | task 0 counted 1,859 to 7,009 cycles |

`latest`'s margin depends on where the code falls: its worst start came 185 cycles
after due, for a limit of 120, but 122 with the code of the commit before. The checks
themselves never come above 58 cycles.

One fault is left out of the script because it changes nothing: forwarding a result
to an instruction of another window. A bubble always separates the last instruction of
one window from the first of the next, and the run with that check removed for rs1 gave
a trace identical to the real core's, cycle for cycle (header of
`tools/edf_mutants.sh`).

What the checks missed at first, and how they were fixed:

- `latest` (the selection picks the latest deadline) passed the first version of the
  checker. The wrong task started first, but each earlier deadline preempted it within
  a few cycles, so the order of events looked like EDF; only the lost time gave it
  away. The checker allowed two ticks then. It now
  allows 120 cycles.
- `tie` passed because `CheckEDF` never produces equal deadlines. `CheckTies` was added
  to cover that; with ties preempting by default, the strict variant `CheckTiesStrict`
  now catches it.
- A review found that the checker ignored instances arriving on the same tick as a
  start: a later deadline could start first and be preempted within the tick unseen.
  The checker now places each tick's start to the cycle. A synthetic trace of that
  fault now fails, whether the correction comes 45 cycles late (wrong order) or 135
  (too late).
- The same review, and a second one, found bugs in the unit and the kernel, all fixed
  before the runs above:
  - an overrun lost when software cleared `EDFOVR` in the same cycle;
  - an early release counting an instance as an overrun when it was on time;
  - the early-release wait blocking tasks with earlier deadlines;
  - a debugger's read of `EDFNEXT` claiming a slot;
  - task levels able to use up the register windows;
  - slot numbers of `EDF_SLOTS` or more aliasing real slots;
  - `OSCreateTask` doing nothing after the start;
  - an overrun not counted when the deadline equals the period.

## Cost

Placed and routed on 2026-12-13 for an ECP5 LFE5U-85F, speed grade 6 (the FPGA of the
ULX3S 85F, "On a board"), with nextpnr-ecp5 0.11.1 from YosysHQ's OSS CAD Suite of
2026-12-12 (`tools/fmax.sh`). The core is configured as on the RP2350, except that the
register file has no reset, so it can sit in RAM. A wrapper, `sim/fmax/fmax_top.v`,
feeds the core's ports from a shift register and folds its outputs into one pin, so
nothing is optimised away and every path runs from register to register.

| Core | Max frequency, seeds 1, 2, 3 (MHz) | Logic cells | Flip-flops | Block RAMs |
|---|---|---:|---:|---:|
| Hazard3 as on the RP2350 | 20.12, 19.91, 20.67 | 12,818 | 1,872 | 0 |
| with Xh3edf, 8 slots | 15.80, 16.15, 15.65 | 21,903 | 3,336 | 0 |
| with Xh3edf and 16 windows | 16.44, 16.33, 16.31 | 22,070 | 3,352 | 2 |

- Xh3edf adds about 9,100 logic cells and 1,500 flip-flops: about two thirds more
  cells and four fifths more flip-flops. Most of it is 8 slots of four 32-bit
  registers, three comparisons with the time per slot, and the selection's chain of 8
  deadline comparisons.
- It lowers the maximum frequency by 20 % on the mean of three seeds; the seeds alone
  vary by up to 4 %. Before the total bandwidth server it was 11 to 12 % (17.9 MHz).
  The server's own paths are not the cause: with its two comparisons with the time
  taken from registers instead, the unit made 16.45, 15.71 and 15.52 MHz, no faster.
  The longest paths run through the multiplier and the CSR unit's interrupt logic.
  Probably the extra logic spreads the rest of the design out.
- Where it goes (2026-12-14, the unit with windows, seeds 1 and 2: 15.34 and 15.77 MHz
  as it is). A flip-flop on the unit's interrupt lines, between the test that the best
  slot preempts and Hazard3's interrupt controller, gave 18.06 and 17.02 MHz, as much as
  the lines cut off altogether (17.71 and 16.89). That path is the comparison of the
  best deadline with that of the task on top, then the priority of 80 interrupts, which
  Hazard3 takes unregistered here (`IRQ_INPUT_BYPASS`), then the trap. The flip-flop
  would cost every preemption a cycle, and is not in. Beyond it nothing single stood
  out: taking `EDFNEXT`, `EDFSTART` or the claim out of the unit, on top of the
  flip-flop, left 16.6 to 18.4 MHz. 4 slots instead of 8 made no difference, and 2
  slots gave 17.2 and 17.3. Nor did a slower multiplier, no branch predictor or the
  slower branch comparison help: Hazard3's options gave 15.3 to 16.4 MHz.
- The synthesis itself moves these figures. Adding a wire tied to 0 to the CSR unit,
  for the overrun line, took the plain core from 13,282 cells and 19.3 MHz on average
  to 12,818 and 20.2, with the same logic: yosys and abc depend on the order of the
  netlist. A difference of a few percent between two variants is within that noise.
- The 16 windows take two of the 208 block RAMs and little logic: 167 cells in this
  run, 835 and 93 in the two before, within the noise above. With the register
  file reset, as on the RP2350, they would be 16,384 flip-flops instead, which is why
  `tb-edfw` builds without that reset.
- About 19 MHz is slow even for the plain core: this configuration was written for the
  RP2350's silicon, not for an FPGA. A configuration suited to an FPGA has not been
  tried.
- The largest variant uses 22,070 of the LFE5U-85F's 83,640 logic cells, about a
  quarter. The board's SoC around it fitted an LFE5U-25F only with 48 KiB of SRAM and 90 %
  of its logic, before its I2C controllers and watchdog; with them it took 26,250 cells
  (`fpga/README.md`), more than the 25F's 24,288.
- The budgets took the SoC from 26,250 cells to 27,707, 33 % of the 85F, and from
  15.81 to 15.73 MHz, within the noise above (2026-12-14). Their four arrays of eight
  24-bit counts are 768 flip-flops.
- What Escapement's port needs of the RP2350, TIMER0, the clocks, SIO and the GPIO
  (`fpga/README.md`, "Escapement's port"), took it to 29,021 cells, 35 % of the 85F,
  and 15.66 MHz (2026-12-14).
- The second core and what the two share, a striped SRAM with a port for each, an
  arbiter in front of the peripherals and an exclusive monitor, took it to 55,733
  cells, 66 % of the 85F, and 14.49 MHz (2026-12-15, one seed).
- Three changes then took the SoC to 17.16, 16.35 and 16.83 MHz on seeds 1 to 3, from
  14.49, 14.65 and 14.91, and to 46,019 cells, 55 % of the 85F, with no cycle added
  (2026-12-15). The critical path read in the netlist ran from the stack through the
  test that the best preempts, the priority of 80 interrupts and `MEINEXT`'s read into
  the merge of a CSR write with the read, and from there into the unit's write of
  `EDFREL`: a path no instruction takes, an address being `MEINEXT` or `EDFREL`, not
  both. The unit now merges its writes with its own read, which is the CSR unit's
  whenever it is written; yosys proves the CSR unit's registers and outputs the same
  before and after.
  `absdl[top]` is kept in a register, which follows every write of `absdl`, so that the
  test that the best preempts no longer reads it through the stack; a bounded proof
  finds it equal for 16 cycles from reset. On the FPGA only, `IRQ_IMPLEMENTED` keeps
  the lines the SoC has, 0 to 3, the spare 46 to 51 that software forces, and the
  scheduler's 16; the others' bits of `meiea`, `meifa` and `meipra` read 0. The
  flip-flop on the unit's interrupt lines above, tried on top, gave 16.79, 16.87 and
  16.20 MHz: nothing more, and it is not in.
- Four more took it to 20.88, 21.53 and 21.73 MHz, with 46,032 cells and no cycle added
  (2026-12-15). The critical path had become Hazard3's own: the instruction decoded,
  the load or store's address added, the PMP's 11 regions checked, and the result
  stalling the pipeline. The stall now waits on whether the bus is free, not on the
  PMP: an access the PMP refuses traps once the bus is free rather than at once, and
  `sw/edf/PmpCheck.c` checks such refusals, alone and behind a store to the bus.
  On the FPGA only regions 0 to 3 are dynamic; Escapement's stack guard takes region 0,
  and 4 to 7 are off for good. Regions 8 to 10, the RP2350's hardwired ones, took
  writes to their `pmpaddr` all the same, so their comparators were whole; they are
  read only now, as on the chip. `EDFREL` takes the value written as it is, not
  merged with its read, the time: `csrrs` and `csrrc` on it now write their operand,
  which cuts a path through the unit's read. Xh3irq merges its writes with its own read
  too, and the other CSRs' merge no longer reads either unit. yosys's equivalence
  check of the CSR unit against the one before did not conclude in five hours and was
  stopped; the benches' images give the same cycles as before, each one.

## Measured

On the bench (`sim/rp2350`) on 2026-12-15 (the first rows on 2026-12-13), 150 cycles
per tick, from the arrival to the task's first instruction. Each Xh3edf figure is the
mean of 90 instances, the first 10 discarded.

| Kernel and core | Bench | Cycles | Range |
|---|---|---:|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF (`LatencyPico2`, e94b33b) | `tb` | 480.9 | 477-484 |
| the same, built with the core's extensions (Zba, Zbb, ...) and data in SRAM4-7 (`docs/ideas.md`) | `tb` | 471.1 | 471-473 |
| Cortex-M33 of the same chip, on the Pico 2 (Escapement, 2026-11-06) | | 371 | |
| no kernel: the task is the alarm's handler (`sim/rp2350/sloth`) | `tb` | 37.7 | 36-39 |
| **Xh3edf** (`LatencyEDF`) | `tb-edf` | **43.9** | 42-45 |
| **Xh3edf and windows** (`LatencyEDFW`) | `tb-edfw` | **22.0** | 21-24 |
| **Xh3edf, windows, released a tick early** (`LatencyTickWL`) | `tb-edfw` | **8.3** | 8-9 |

`LatencyEDF` and `LatencyEDFW` are Escapement's own `LatencyPico2.c`, unchanged, built
against `sw/edf/Escapement.h`. They measure from the idle loop's last timestamp.
`LatencyTick.c` measures from the tick of the arrival instead: 40.0 cycles without
windows, 20.0 with. The early-release figure is a `LatencyTick` one too: the handler is
already waiting at the arrival tick, so the 8.3 cycles cover leaving the wait loop and
calling the task.

With windows the handler keeps `mepc`, `mstatus` and `MEICONTEXT` in its own `s0` to
`s2`, which the tasks it calls keep, rather than on the stack (2026-12-15): eight
instructions fewer each time, which took `LatencyEDFW` from 26.9 to 22.0 and
`LatencyTickW` from 24.3 to 20.0. `LatencyTickWL` went from 7.5 to 8.3: its path runs
none of those instructions, and the wait loop, three instructions, now meets the tick
at another phase.

These figures shift by up to about 2.5 cycles, either way, with where the code sits in
memory: a 32-bit instruction that is not aligned on 4 bytes takes a cycle more to
fetch. Changes elsewhere in the kernel move the code, and so the figures: before the
overrun handler was added, the same images measured 42.0 and 26.9, and the sources of
f8cbd3c, 41.5 and 24.5, with the handler's path unchanged. The table gives the current
sources as built by `make -C sw/edf`.

Escapement's `LatencyPico2` of v0.2.0-rc1, built for its own port, still measures 480.9
on `tb-edf` and `tb-edfw`: with `MWINDOWS` off, the extended core runs Escapement
unchanged.

None of this has run on silicon. The bench was calibrated against the RP2350's Hazard3
to within 1.5 cycles (`README.md`); the unit and the windows, new logic, ran on an FPGA
from 2026-12-16 (below) and gave the bench's figures.

## On a board

`fpga/` puts the core of `tb-edfw` on a ULX3S 85F (LFE5U-85F) at 18.75 MHz, 12.5 before
2026-12-16, with 64 KiB
of SRAM that neither port waits for, Hazard3's debug module on the FPGA's JTAG port, a
UART for a console and two I2C controllers with the RP2350's registers. Its README says
how to build it and run an image. There a tick is 150 cycles, 8 us (125, 10 us, at
12.5 MHz).

Without wait states or contention, its figures are not the table's: the same sources,
built for its memory, give 43.0 cycles for `LatencyEDF`, 23.0 for `LatencyEDFW` and
9.0 for `LatencyTickWL` (2026-12-15, the handler keeping the trap's CSRs in `s0` to
`s2`; 24.4 and 7.0 before, the last moved as on `tb-edfw` by the phase of the wait).
The SoC, simulated whole, and `tb-edfw --no-contention` agreed on the earlier figures
to the cycle at a tick of 150 (2026-12-14).
The SoC's figure for `LatencyEDF` went from 40.0 to 43.0 when the overrun handler moved
the code, which shows how much placement matters without wait states. `CheckEDFW`
passes on the SoC too. Placed and routed, the SoC reaches 15.5 MHz and uses 29 % of the
logic cells and 66 of the 208 block RAMs, 64 of them for its SRAM.

Escapement Forth runs on the SoC, its console the idle loop and its slots the kernel's
tasks (`sw/forth`), and its I2C examples run there unchanged; `tools/check_forth.py`
checks both in the simulation.

On the board itself, 2026-12-16, `LatencyEDFW` gave 23.0 cycles, every instance 23,
as simulated; `CheckEDFW`, `CheckEDFWL`, `CheckTBSWL`, `CheckOverrunW` and
`CheckBudgetW` passed, and so did an hour of `SoakEDF`. The board found the time
running on through a debugger's halt, now stopped ("The unit"). All the figures are
in `fpga/README.md`, "On the board".
