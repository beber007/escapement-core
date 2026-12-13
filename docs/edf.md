# Xh3edf: the core schedules the tasks

Idea 2 of `docs/beyond.md`, built: the tasks of an earliest-deadline-first kernel are
released, ordered by deadline and preempted by the core itself, and run as the handlers
of the interrupts it raises. Started on 2026-12-12.

## Why it can work

Escapement's contexts nest last in, first out: a task runs to the end of its instance
on one shared stack, and a task preempted waits under the one preempting it until that
one ends (`docs/beyond.md`, "What the code says"). An interrupt controller with levels
of preemption nests its handlers the same way. So a task can be a handler, and the
kernel's ready queue, arrival queue, timer driver and context switch become one rule in
hardware: take the ready task whose deadline is earliest, if it is earlier than the
running one's.

## The unit

`hazard3/hdl/hazard3_edf.v`, in `hazard3_csr.v`, under `EXTENSION_XH3EDF`.

- **Slots**, `EDF_SLOTS` of them (8 on the bench): a task each, with its next arrival,
  its period (0 for an event-driven task), its relative deadline, and once released its
  absolute deadline; flags periodic, ready, active (released and not ended).
- **A time base** of 32 bits, a tick every `EDFCTRL[31:16] + 1` cycles (150 on the
  bench: a microsecond at 150 MHz). Times wrap; a is before b when a - b, signed, is
  negative, which holds while no two times compared lie 2^31 ticks apart. Escapement's
  machinery of the 2^30 wrap (`_OSTimerIsOverflow`, alarm 1) has no counterpart.
- **Releases**: every slot compares its arrival with the time, in parallel, each cycle.
  At its arrival a periodic slot becomes ready and active, its absolute deadline the
  arrival plus the relative one, and its next arrival a period on. An event-driven
  slot is released by a write of its number to `EDFREL`, its deadline counted from
  then; a slot number beyond `EDF_SLOTS` addresses nothing.
- **Late instances**: an arrival that finds its slot still active, the instance before
  not yet ended, holds the new one (`EDFCFG` bit 3), with its own deadline, and
  releases it as the one before ends. It counts an overrun (`EDFOVR`) only when the
  instance before has passed its deadline, at the instant, where Escapement finds it at
  the next round; an arrival that finds an instance held already is dropped, and
  counted. So a task whose deadline is its period, ending in its last tick but not yet
  out of its handler, loses nothing.
- **The selection**: the ready slot of the earliest deadline, the lowest number among
  equals, computed over all slots and registered, one cycle.
- **The stack of running tasks**: up to 16 slots, the one on top running; 14 with 16
  windows of registers, so that the window of the code the tasks preempt and one for
  an exception in a task remain.
- **The request**: line d of the unit, external interrupt `EDF_IRQ_BASE + d` (64 + d on
  the bench) at Xh3irq priority d, is raised when the stack holds d tasks and the
  selected slot's deadline is strictly earlier than the top's (any ready slot when the
  stack is empty). Line d's handler runs at level d + 1, where line d + 1 can preempt
  it, and no line below.
- **The claim and the end**: reading `EDFNEXT` pushes the selected slot, if it still
  preempts, and returns its number (bit 31 when none does); writing `EDFDONE` pops the
  task on top and ends its instance.

Its CSRs, custom machine-mode ones from 0xbc0 (`hazard3_csr_addr.vh`):

| CSR | Address | |
|---|---|---|
| `EDFCTRL` | 0xbc0 | bit 0 enable; 31:16 cycles a tick, less one |
| `EDFTIME` | 0xbc1 | the time, in ticks |
| `EDFSEL` | 0xbc2 | the slot the next five address |
| `EDFARR` | 0xbc3 | its next arrival |
| `EDFPER` | 0xbc4 | its period, 0 for an event-driven task |
| `EDFDL` | 0xbc5 | its relative deadline |
| `EDFABS` | 0xbc6 | its absolute deadline, read only |
| `EDFCFG` | 0xbc7 | bit 0 periodic; bits 1 ready, 2 active, 3 late, read only |
| `EDFOVR` | 0xbc8 | overruns, a bit a slot, write 1 to clear |
| `EDFNEXT` | 0xbc9 | read: claim the slot that preempts, bit 31 if none; not in debug mode |
| `EDFDONE` | 0xbca | write: end the task on top; read: the depth |
| `EDFREL` | 0xbcb | write: release that event-driven slot, unless active |
| `MWINDOWS` | 0xbcc | bit 0: traps move the window of registers; off at reset |
| `EDFLEAD` | 0xbcd | ticks by which periodic releases come early |
| `EDFPHASE` | 0xbce | cycles since the last tick, read only |
| `EDFSTART` | 0xbcf | the arrival of the task on top, read only |

### Where it differs from Escapement's kernel

- **Ties.** Escapement inserts a task in its ready queue before those of an equal
  deadline (`ReadyQueueInsertTestKey`, `<=`), so a task arriving with the running
  task's deadline preempts it. The unit preempts only on a strictly earlier deadline,
  which spares that switch; among ready slots of equal deadlines it takes the lowest
  number. Both are EDF; they order ties differently.
- **Period.** Below 2^31 ticks, 36 minutes at 1 MHz, where Escapement takes 2^46.
- **Slots.** A fixed number, a task each; Escapement allocates as many as memory allows.

## Windows of registers

`REGFILE_WINDOWS` (16 on `tb-edfw`), in `hazard3_core.v`: idea 1 of `docs/beyond.md`.
The register file holds 16 windows of 32 registers. Once software sets `MWINDOWS`, each
trap entry moves to the next window and each `mret` back, so that a handler finds
registers of its own and the code it interrupted finds its own again, untouched; `sp`,
`gp` and `tp` lie in window 0 for all, the one stack shared. The instructions in M and
in the stage after it keep the window they ran in: their write lands there, and the
bypass serves their result only to an instruction of the same window. Traps must not
nest deeper than 15; Xh3edf keeps its tasks two windows short of that.

The configuration is checked as the core is built: Xh3edf without Xh3irq, with fewer
than 16 interrupts from `EDF_IRQ_BASE`, fewer than 4 bits of priority, or `EDF_SLOTS`
out of 1 to 16, stops the elaboration.

`MWINDOWS` is off at reset, so that software written for one file of registers runs
unchanged: Escapement's RISC-V port does not run with it on. Its context switch saves,
from within a handler, the registers of the task it interrupted (`SAVE_CALLER` in
`_OSContextSwapHandler`), which with windows on lie in the window below and are not
the handler's to see; a task it starts then runs in the window of the one it preempted.
On 2026-12-13, with the windows on from the reset, `LatencyPico2` of v0.2.0-rc1 counted
latencies of millions of cycles: the idle task, its registers overwritten, no longer
stamped.

With windows, the handler of `sw/edf` (`EDF_WINDOWS`) saves only `mepc`, `mstatus` and
`meicontext`.

## The kernel

`sw/edf/`: the part of Escapement's API the hard kernel's periodic tasks use
(`Escapement.h`: `OSCreateTask`, `OSEndTask`, `OSStartMultitasking`, `_OSIdleHook`),
with `OSCreateEventTask` and `OSReleaseTask` for event-driven tasks. `OSCreateTask` fills
a slot; `OSStartMultitasking` sets the lines' priorities and enables, releases every
periodic task 20 ticks on, and runs the idle loop.

The handler (`edf_a.S`) is Escapement's external one, with the claim in place of
`_OSIOHandler`: it saves the registers a call does not keep, `mepc`, `mstatus` and
`meicontext`, reads `meinext` to set the level, claims a slot, and calls its task with
interrupts enabled. When the task returns or calls `OSEndTask`, the handler writes
`EDFDONE` and claims again: a task that now preempts the one below starts without a
return and an entry.

What it leaves out of Escapement: the (m,k)-firm and power-aware kernels, the event
descriptors and suspended tasks of `OSCreateSynchronousTask` (an event-driven task here
is released whole, not resumed), live creation, the deadline-monotonic algorithm (a
fixed key in place of the deadline would give it), the second core.

## The release anticipated

Idea 3 of `docs/beyond.md`. The core knows each periodic arrival in advance, so it need
not wait for it to start the entry. With `EDFLEAD` set to k ticks, a periodic slot is
released k ticks before its arrival, its deadline still counted from the arrival; the
handler takes the interrupt, claims the slot, and waits for the arrival (`EDFSTART`, the
arrival of the task on top, against `EDFTIME`) before it calls the task
(`sw/edf`, `EDF_LEAD`). The task then starts on the tick of its arrival, the entry paid
before it. The task it preempts loses those k ticks earlier, the same time in another
place. The handler waits with interrupts on, so that a task of an earlier deadline
arriving meanwhile preempts the wait.

`EDFPHASE`, the cycles since the last tick, lets a task time an instant within a tick:
`sw/edf/LatencyTick.c` times its path from the very tick of its arrival, where
`LatencyPico2` counts from the idle loop's last stamp, which an early release interrupts
before the arrival.

## Verified

`sw/edf/CheckEDF.c` runs six periodic tasks of constrained deadlines, of density 0.99,
and an event-driven one that the shortest releases at each of its instances; each logs
its start and its end. `tools/check_edf.py` replays the log against EDF, to the cycle:
each start is of a released instance of the earliest deadline among those released by
its claim, strictly earlier than the one it preempts; each end is of the task on top
and within its deadline; an instance due to run starts within 120 cycles of the
instant it became due, its arrival's edge or the end that left it first; every
instance whose deadline passed has ended; no overrun.
`CheckTies` (`CHECK_TIES`) adds two tasks whose deadlines fall equal while one of them
runs, which must not preempt it.
The idle loop sets the sixteen registers a call does not keep, and s0 and s4 to s11,
and checks them without end, so that a handler or a task that leaves one changed in
the code it preempted is caught (`RegisterFault`). It leaves out gp and tp, which no
handler writes, and the registers of a preempted task, which it does not see.

`tools/edf_mutants.sh` puts faults into the unit and the windows one at a time, each of
which the check must catch.

On 2026-12-13, CheckEDF passed over two hyperperiods, 776 starts and some 38,000 turns
of the idle loop's check of its 25 registers, on `tb-edf`, on `tb-edfw` with windows, and
with windows and the release a tick early; the longest start after its instance became
due was 51 cycles, 56 with the early release. CheckTies passed over 260 starts. Each of
the five mutants was caught, and the script fails unless all are:

| Mutant | Fault | Caught by |
|---|---|---|
| `latest` | the selection takes the latest deadline | starts 121 to 192 cycles after due, at some 30 ticks |
| `tie` | an equal deadline preempts | task 1 preempts task 0, deadlines equal |
| `deadline` | the absolute deadline counted with the period | a preemption out of order |
| `reclaim` | a claim leaves its slot ready | a start with no instance released |
| `nopush` | a trap does not move the window | an end of a task not on top |

Two were missed first, and say what the check lacked. `latest` left the order of the
events as EDF's: a later deadline claimed first is preempted at once by each earlier
one, in a few cycles, until the earliest runs, and the bound of two ticks then in the
check hid the 193 cycles lost; the bound is now in cycles. `tie` never met equal
deadlines in CheckEDF's set, whence CheckTies. A sixth fault, the bypass serving a
result across windows, is equivalent: its run gave the trace of the core as it is,
cycle for cycle (`tools/edf_mutants.sh`, its header).

A review of the work then found the check blind where two instances arrive on one tick:
it neither held a start against an instance of the same tick nor timed it, so that a
later deadline started first and preempted within the tick passed. The check now
places each tick's edge to the cycle and holds a start against every instance released
by its claim; a synthetic trace of that fault fails it (in 45 cycles: out of order; in
135: late). The same review found an overrun lost when `EDFOVR` was written in its
cycle; an instance in time counted as an overrun, and the next dropped, when released
early; the early release's wait blocking an earlier deadline; a debugger's read of
`EDFNEXT` claiming a slot; windows that 16 levels of tasks could exhaust; and slot
numbers beyond `EDF_SLOTS` aliasing. All are fixed, and the runs above are of the fixed
core.

## Cost

Synthesised by yosys 0.71 for the ECP5 (`synth_ecp5`, the FPGA of the ULX3S), the whole
core as on the RP2350, the register file without its reset (`RESET_REGFILE = 0`), so
that it may lie in RAM, 2026-12-13:

| Core | LUT4 | Flip-flops | RAM |
|---|---:|---:|---|
| Hazard3 as on the RP2350 | 11,441 | 1,649 | 32 LUT RAMs |
| with Xh3edf, 8 slots | 17,525 | 3,063 | 32 LUT RAMs |
| with Xh3edf and 16 windows of registers | 17,287 | 3,088 | 2 DP16KD |

The unit costs some 6,100 LUTs and 1,400 flip-flops, half the core again: its 8 slots
of four 32-bit registers, their 8 comparators with the time, and the selection, a chain
of 8 comparisons of 32 bits. The windows cost two of the ECP5's 208 block RAMs and no
logic. The ULX3S 85F has 83,640 LUTs: the core with both takes a fifth. With the
register file reset, as the RP2350 configures it, the 16 windows are 16,384 flip-flops
and 53,381 LUTs, which is why `tb-edfw` drops the reset.

Not measured: the frequency. nextpnr was not installed, and the selection's chain of
comparisons, the longest new path, is the first to watch; a tree, or a selection over
two cycles, would shorten it.

## Measured

On the bench (`sim/rp2350`), 150 cycles a tick, 2026-12-13, means of 20 instances after
the first ten, from the arrival to the task's first instruction:

| Kernel and core | Bench | Cycles | Spread |
|---|---|---:|---:|
| Escapement v0.2.0-rc1, hard kernel, EDF (`LatencyPico2`, e94b33b) | `tb` | 480.9 | 477-484 |
| the same, the core's extensions and its data in SRAM4-7 (`docs/ideas.md`) | `tb` | 471.1 | 471-473 |
| Cortex-M33 of the same chip, on the Pico 2 (Escapement, 2026-11-06) | | 371 | |
| the Sloth floor: no kernel, the task the alarm's handler (`sim/rp2350/sloth`) | `tb` | 37.7 | 36-39 |
| **Xh3edf** (`LatencyEDF`) | `tb-edf` | **41.5** | 41-42 |
| **Xh3edf and windows** (`LatencyEDFW`) | `tb-edfw` | **24.5** | 24-25 |
| **Xh3edf, windows, the release a tick early** (`LatencyTickWL`) | `tb-edfw` | **7.5** | 7-8 |

`LatencyEDF` and `LatencyEDFW` are Escapement's own `LatencyPico2.c`, built against
`sw/edf/Escapement.h` (`make -C sw/edf`): they count from the idle loop's last stamp.
`LatencyTick.c` counts from the tick of the arrival by the unit's clock, and agrees with
them where both hold: 41.5 without windows, 24.4 with. With the release a tick early it
is 7.5, 7 or 8: the cycles from the end of the handler's wait to the task's reading of
the clock, the entry paid before the arrival. The wait polled with interrupts off at
first, 10 cycles at every instance; with them on, so that an earlier deadline arriving
meanwhile preempts it, the call is shorter, and the poll's grain of a cycle shows.

Escapement's `LatencyPico2` of v0.2.0-rc1 counts 480.9 on `tb-edfw` too, the windows
off: the core with both extensions still runs Escapement's port unchanged.

None of this ran on silicon: the bench was calibrated on the RP2350's Hazard3 within 1.5
cycles (`README.md`), and the unit and the windows are new logic in that model.
