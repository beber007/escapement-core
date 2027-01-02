# Glossary

The terms the documentation uses, each defined once.

## Scheduling

**Task.** A function the kernel runs repeatedly: at each period (a *periodic* task) or
each time software releases it (an *event-driven* task).

**Instance.** One run of a task, from its release to its end. Every instance runs to
completion: it may be preempted, but it never blocks and resumes.

**Arrival.** The time at which a periodic instance is due to start.

**Release.** The moment the scheduler makes an instance ready. For a periodic task it
is the arrival, or a few ticks before with early release. For an event-driven task
it is when software asks, or later if the server makes it wait.

**Deadline.** The *relative* deadline is a task's parameter: how long after its
arrival an instance must have ended. The *absolute* deadline is an instance's: its
arrival plus the relative deadline, or what the server gives.

**EDF, earliest deadline first.** The scheduling rule: run the ready instance whose
absolute deadline is the earliest.

**Preempt.** To start an instance while another is running, which waits under it
until it ends.

**Tie.** Two instances with equal absolute deadlines. Under the *preempting* rule,
Escapement's, the newcomer preempts; under the *strict* rule it waits.

**Overrun.** A periodic task still running an instance when its next arrival comes.
That release is skipped.

**Density.** A task's execution time over its relative deadline. A task set's density
is the sum.

**Hyperperiod.** The least common multiple of the tasks' periods: the schedule
repeats after it.

**TBS, total bandwidth server.** The rule that gives event-driven instances their
deadlines: the later of the release and the last deadline the server gave, plus the
task's *workload*.

**Workload.** For an event-driven task, its execution time over the share of the
processor left to event-driven tasks. It is the slot's relative deadline.

**DMS, deadline-monotonic scheduling.** Fixed priorities, the shortest relative
deadline the highest. One of Escapement's schedulers; the unit has it with
`EDF_DM`, under `EDFCTRL` bit 3.

**(m,k)-firm.** A task that must meet at least *m* of any *k* consecutive deadlines:
Escapement's soft kernel. Its instances are *mandatory* or *optional*.

## The scheduler unit

**Xh3edf.** The custom extension of Hazard3 that holds the scheduler unit. The name
follows Hazard3's own extensions (Xh3irq, Xh3pmpm, Xh3power).

**The unit.** The scheduler in the core, `hazard3/hdl/hazard3_edf.v`.

**Slot.** One task's place in the unit: its arrival, period, relative deadline,
absolute deadline, flags and budget. The unit has `EDF_SLOTS` of them, 8 here. Slots
are numbered from 0.

**Ready, active.** Flags of a slot. *Ready*: released and not yet claimed. *Active*:
released and not yet ended, so ready or running or preempted.

**Pending, kept.** States of an event-driven release. *Pending* (or *waiting*): the
release waits for the slot's previous deadline. *Kept* (the `signal` flag): the
release found the slot active and will be made when the instance ends.

**Waiting (an optional instance).** Of an (m,k)-firm slot: arrived, and neither admitted
nor dropped yet.

**Tick.** The unit of the scheduler's time: `EDFCTRL[31:16] + 1` cycles. 150 cycles
here, which is a microsecond at the RP2350's 150 MHz and 8 us at the SoC's 18.75
MHz.

**The time.** The unit's 32-bit count of ticks, `EDFTIME`.

**Phase.** The cycles since the last tick, `EDFPHASE`.

**Stack of running tasks.** The unit's record of which slots are running or
preempted, the running one *on top*. Its *depth* is the number of tasks on it.

**Claim.** The handler's read of `EDFNEXT`, which pushes the selected slot on the
stack and returns its number.

**Level.** A preemption level of Xh3irq. The unit's interrupt line *d* is raised when
the stack holds *d* tasks; its handler runs at level *d* + 1, or *d* + 2 under a kernel
that uses the (m,k)-firm slots.

**Trap level.** The unit's own count of trap entries less `mret`s. A task is charged
only while the trap level equals the stack's depth. `EDFOPT`'s bit 6 takes
the admission handler out of it, and bit 7 puts it back.

**Early release, lead.** Releasing a periodic slot `EDFLEAD` ticks before its
arrival, so that the handler is entered in advance and the task starts on the
arrival's tick.

**Budget.** A slot's allowance of cycles per instance, `EDFBUD`. The unit counts the
cycles the instance itself runs and flags the first one past the budget.

**Hook.** A function the kernel calls on an overrun (the *overrun hook*) or a budget
spent (the *budget hook*).

## The core

**Hazard3.** Luke Wren's RISC-V core, the processor of the RP2350.

**Xh3irq.** Hazard3's interrupt controller: external interrupt lines with priorities
and nested preemption. Its registers include `meinext`, `meicontext`, `meiea`,
`meipra`.

**Register window.** One set of the 32 general registers. With windows on, a trap
entry moves to the next window and an `mret` moves back. `sp`, `gp` and `tp` are
shared by all windows.

**`wp`.** The window pointer: the window of the instructions being decoded.

**KEEP.** Bit 1 of `MWINDOWS`. It marks the next `mret` as not a trap's exit, so that
it moves no window and no level: the way into a U-mode task.

**PMP.** RISC-V's physical memory protection: regions of memory with read, write and
execute rights for U-mode.

**M-mode, U-mode.** RISC-V's machine and user privilege modes.

**ECO.** An engineering change order: a fix applied to a chip's metal layers after
its design was frozen. The RP2350 carries two over Hazard3 v1.0-rc1.

## The platforms

**The bench.** `sim/rp2350`: one core on a model of the RP2350's bus, simulated with
CXXRTL. Its builds are `tb` (the RP2350's core), `tb-edf` (with Xh3edf), `tb-edfw` (with
Xh3edf and register windows) and `tb-edfmk` (with the (m,k)-firm slots besides).

**The SoC.** `fpga/`: the two-core system built around the core for a board.

**`soc_sim`.** The SoC simulated whole with CXXRTL.

**The board.** A ULX3S 85F, an open-hardware board with a Lattice ECP5 LFE5U-85F
FPGA.

**Wait state.** A cycle a bus access waits for its answer.

**Contention.** On the RP2350, the core's instruction and data ports taking turns on
an SRAM bank both reach in the same cycle.

**Pico 2.** The Raspberry Pi board around the RP2350, on which Escapement's figures
were measured.

**The port.** Escapement's own RISC-V port to the RP2350's Hazard3, which runs on the
SoC unchanged and schedules in software.

**Hard kernel, soft kernel.** Escapement's kernels for hard deadlines and for
(m,k)-firm tasks. A third, the power-aware kernel, changes the processor's speed.

**Escapement Forth.** A Forth for Escapement
([escapement-forth](https://github.com/beber007/escapement-forth)). Its console runs
in the idle loop, and its *slots* are periodic tasks that run Forth words. These
slots are the Forth's own and take one scheduler slot per period.

**Image.** A program built for one of the platforms, an ELF file.

**Mutant.** A copy of the hardware with one fault injected, which a check must catch.
