# Beyond the list: six ideas for escapement-core

The proposal the design came from. It was written on 2026-12-12, before any of it was
built, after a reading of the 41 ideas of [ideas.md](ideas.md), the bench
(`sim/rp2350`), Hazard3's RTL, and Escapement's hard kernel, RISC-V port and timer
driver. It is kept as written, apart from the notes that say what became of each idea,
because the reasoning still explains the design.

Read it as a proposal: every cycle figure for a design that did not exist yet is an
estimate, and is marked as a guess where it is one. The table below, and
[results.md](results.md), say what was measured since. Prior art is cited from memory,
without a search of the literature, so "none known" means only that. The text was
drafted with an AI assistant.

## What became of the six

| Idea | Status | Estimated | Measured |
|---|---|---|---|
| 1. The context stack: register windows | built ([edf.md](edf.md), "Register windows"), with one difference: `mepc`, `mstatus` and `meicontext` are not stacked with the windows, the handler keeps them | 478 to about 360 cycles with the kernel unchanged | not measured in that form: Escapement's port does not run with windows on |
| 2. Tasks are deadline-ordered interrupts | built: Xh3edf ([edf.md](edf.md)), with a handler in software between the interrupt and the task rather than a trap straight to the task | 5 to 8 cycles | 22.0 cycles with windows, 43.9 without |
| 3. Anticipated release | built: early release ([edf.md](edf.md), "Early release"), the wait in the handler rather than in the core | 0, no jitter | 8.3 cycles, 8 to 9 |
| 4. A reservation with a lease | not built | | |
| 5. Laxity as a register | in part: budgets, counted per slot ([edf.md](edf.md), "Budgets"); no zero-laxity trap | | |
| 6. A flight recorder | not built | | |

The "Sloth floor" the proposal asks for, a task that is the alarm's handler on the
stock core, was measured at 37.7 cycles, against a guess of 60 to 70.

## What the code says, and the ideas rest on

**The profile, run again.** `sim/rp2350/tb LatencyPico2.elf --profile LatencyTask 10
| tools/profile.py LatencyPico2.elf`, on the image found in Escapement's `build-riscv/` (its commit not
checked), counts 475 cycles, against the 478 of the first profile
([results.md](results.md#where-the-cycles-go-in-software)), in the same proportions:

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

One thing the profile shows: the kernel's soft timer interrupt, an external one, is
already taken without leaving the handler (`meinext` offers it in the same pass). So
idea 2 of the list, tail-chaining, is done in software between external interrupts;
there is one entry and one exit, plus the context switch's own, a machine software
interrupt taken after the `mret`.

**Escapement is a single-stack, run-to-completion kernel.** This is the fact everything
below leans on. In `Escapement_RISCV_a.S` a preempted task's registers go on the one
stack, `_OSStackBasePointer` remembers where, and the preempting task is built on top
(`SwapCreateNewContext`). A task never blocks in the middle of an instance: it ends with
`OSEndTask`, or an event-driven task suspends by becoming a zombie whose stack is wiped
(`ServeSuspendRequest`, `_OSNoSaveContext`). The ready queue is sorted by deadline (or
by priority under DM), so the task below on the stack always has a later deadline than
the one above. Contexts nest strictly last-in first-out, for tasks exactly as for
interrupts.

Said otherwise: **an Escapement task is an interrupt handler whose priority is its
deadline.** Under DM it is literally a fixed-priority handler. No other general RTOS
core can assume this, because their kernels let tasks block and need a stack per task.

**The kernel's round is bookkeeping about time.** `_OSTimerInterruptHandler` reads the
time over the APB, pops the arrival queue, computes `NextDeadline = arrival + Deadline`,
walks the ready queue (`InsertQueue`, an indirect call to `TestKey` per node), computes
the next arrival, walks the arrival queue, and arms the alarm (`_OSSetTimer`: an APB
read, a write, a read). Its worst case is not this path but the 2^30 wrap, which walks
every queue (Escapement's `docs/riscv.md`: the round of `TaskLEDPico2`, max 849 against a mean of 286).

**Hazard3 already has the hooks.** The register file reads synchronously and, with
`RESET_REGFILE = 0`, infers a block RAM (`hazard3_regfile_1w2r.v`); `hazard3_irq_ctrl.v`
keeps a three-deep stack of preemption levels (`preempt`, `ppreempt`, `pppreempt`);
`hazard3_csr.v` has `delay_irq_entry` and `trap_enter_soon`, which hold an interrupt
back or stop new instructions before one; the decoder already sequences multi-cycle
instructions (Zcmp); `hazard3_core.v` drops the reservation at each trap entry and exit
(`mw_local_exclusive_reserved`).

---

## 1. The context stack: one stack of register windows for interrupts and tasks

**The idea.** Since contexts nest last-in first-out, keep them in the register file
itself. The register file becomes K windows of 32 registers (K = 16, say) and a window
pointer. Taking a trap pushes a window, `mret` pops one. Nothing is stored to memory, on
an interrupt or on a task switch. `sp` is copied into the new window on a push, so a pop
also "wipes the stack"; `gp` and `tp` are shared by all windows. `mepc`, `mstatus.MPIE/MPP`
and `meicontext` are stacked with the windows, so the handler saves no CSR either.

**Why it is unusual.** The list's idea 5 is a bank per interrupt level; that helps
interrupts but not the 102-cycle task switch, because on any other kernel tasks do not
nest. Here they do, so the same stack of windows holds the preempted tasks too:
"start a new task above the preempted one" is a push, "the task ended" is a pop. SPARC
has windows per call and Itanium a register stack engine; a window per preemption,
covering both interrupts and tasks, needs a single-stack kernel; no core known to the author
does it. On an FPGA the storage costs no logic: 16 windows are 512 words of block
RAM, in the RAM the register file already infers.

**In Hazard3.**
- `hazard3_regfile_1w2r.v`: the address widened by the window pointer; x3 and x4 mapped
  to window 0. Reads are issued a cycle before decode and a trap flushes the pipeline
  for at least two cycles, so the pointer can change at `trap_enter_vld && trap_enter_rdy`.
- `hazard3_core.v`: the pointer; one extra register write on a push (the copy of `sp`),
  in a cycle the flush leaves free.
- `hazard3_csr.v`: `mepc` and the `mstatus` trap bits become small arrays indexed by the
  pointer. New CSRs: `mwp` (the pointer, read and written), `mwdepth` (high-water mark),
  access to the window below (to plant `a0`, `ra`, `mepc` of a task being started), and
  a trap on overflow.
- `hazard3_irq_ctrl.v`: the `meicontext` stack made K deep.

**In Escapement.** The portable kernel does not change. `Escapement_RISCV_a.S` loses
`SAVE_CALLER`, `RESTORE_CALLER_BUT_A0`, the frame, the 13 stores and loads of `s0`-`s11`
and the `_OSStackBasePointer` chain. The four cases of `_OSContextSwapHandler` become:
resume the preempted task = pop twice; start a new task over the ended one = rewrite the
window below and pop once; start a new task over a preempted one = turn the handler's
own window into the task's and `mret` in place. `OSCreateTask` must refuse (or the port
must count) more live contexts than K minus the interrupt levels in use.

**Effect on the path (guesses, to be measured).** Entry 26 to about 6; exit 30 to about
8; context switch 102 to 25 or 30 (the SIO write of the software interrupt and the state
tests remain). Some 115 to 120 cycles: 478 to about 360, level with the Cortex-M33
(371). Other effects: the interrupt latency of any driver falls by the same 20 cycles
at each end; the stack frames of 80 and 64 bytes per preemption vanish, so the single
stack's worst depth shrinks; the path's memory traffic drops by about 110 accesses, and
with it most of the 5 to 8 cycles of bus contention; the entry is of constant length.
Dual core: nothing shared, one stack per core.

**Measuring.** The bench as it is: `tb LatencyPico2.elf --instances 30`, then
`--profile LatencyTask N`, with the port rebuilt against the new CSRs. `SuspendPico2`
gives the second figure (555 today). `IPCPico2` with its mutant that corrupts `s5`
(Escapement's `docs/riscv.md`) is the right correctness test. First experiment: windows on trap
entry and `mret` only, the external handler stripped of its saves, the context switch
untouched; it should show entry and exit at 6 and 8 and total about 435.

**Risks, hardest part.** riscv-formal and Hazard3's assertions model one register file;
a pointer that moves on traps needs the RVFI model adapted. The debug module must see
the current window. Overflow must be impossible by configuration, not handled (a spill
engine, the list's idea 6, would bring back a variable cost). Code that reads its
caller's registers through the frame breaks; in Escapement only the context switch does.
On an ASIC 16 windows are 16 kbit of storage, a real cost; on the FPGA they are free.

---

## 2. Tasks are deadline-ordered interrupts (Xh3edf)

**The idea.** Make the interrupt controller schedule the tasks. Each task gets a slot in
the core: next arrival, period, relative deadline, entry point, argument, state. The core
has a 64-bit time base. When the time reaches a slot's arrival, the hardware computes the
absolute deadline (arrival + deadline), reloads the arrival (+ period), and marks the
slot pending. The preemption rule of Xh3irq, "take a pending interrupt whose level is
above `meicontext.preempt`", becomes "take the pending slot whose deadline is earlier
than that of the window on top". Taking it is a trap straight to the task's first
instruction, in a fresh window (idea 1), with `a0` the argument and `ra` a magic address
whose jump is the end of the instance. Under DM the key is the fixed priority instead of
the deadline; the mechanism is the same. External interrupts keep a key above every
task.

There is then no arrival queue, no ready queue, no timer driver, no soft timer
interrupt, no context switch, and no 2^30 wrap. EDF is the core's interrupt arbitration.

**Why it is new.** Threads as interrupts is known for fixed priorities (the Sloth
kernels on the interrupt controllers of existing chips; RTIC in Rust). Hardware
schedulers are known as coprocessors next to a core that still runs a kernel and still
switches contexts (Renesas' HW-RTOS, nMPRA, idea 12 of the list). What seems new is
an interrupt controller whose priority is a deadline that the hardware computes from
time, in a core whose windows make the dispatch free. It works only because Escapement
is single-stack; that restriction, usually a limit, here is the lever. It merges the
list's ideas 9, 10, 11, 12, 13, 14, 15 and 35 into one mechanism rather than seven units.

**In Hazard3.**
- A new `hazard3_edf_ctrl.v` beside `hazard3_irq_ctrl.v`: N slots (16 to start), a time
  base, the release logic, a minimum-deadline selector over pending slots. Neither the
  arrival minimum nor the deadline minimum is needed within a cycle: both can be kept by
  a small sequential scan and one comparator against the time, registered. Slots are
  written as CSRs (a slot index and a data window, as `meiea` does with its array).
- `hazard3_csr.v`: a new trap cause whose vector is the slot's entry; the key of each
  window stacked with it; the end of instance (a jump to the magic `ra`, as Arm's
  `EXC_RETURN`) pops and re-arbitrates.
- A release that finds its slot still active counts an overrun and raises a trap, which
  is what `Overrun()` does today, but at the instant it happens.
- For the soft kernel a key bit "optional" above the deadline, so optional instances run
  only when no mandatory one is ready, and the (m,k) pattern counter per slot (idea 34).

**In Escapement.** This did not fit the project's first rule, "the kernel stays as it
is", which was lifted on reading this proposal, for any change to the core or the
kernel. It needs a fourth kernel file beside `EscapementHard.c`,
`EscapementHardPA.c` and `EscapementSoft.c`, with the same API. What it keeps: admission
(`ValidTiming`, the utilisation test), `OSCreateTask` (now filling a slot), the event
descriptors, the FIFO queues and slot buffers, the overrun hook, live tasks. What it
loses: `_OSTimerInterruptHandler`, `InsertQueue`, both `TestKey` functions,
`NextPeriodicArrival`, the time shift, `FinalizeContextSwitchPreparation` (a task can no
longer be caught half-way out of the ready queue: the end of an instance is one
instruction), `RescheduleSynchronousTaskList` and its LL/SC loops, `Escapement_Timer.c`'s
alarm 0 and alarm 1, and all of `_OSContextSwapHandler`. `OSScheduleSuspendedTask`
becomes one CSR write, "pend slot k"; the hardware computes the total-bandwidth deadline
(`max(d, now) + WorkLoad`, an adder and a comparator) and preempts the caller at once if
it must, which is the reason the soft timer interrupt exists today. (Built: [edf.md](edf.md),
"Event-driven tasks".)

**Effect on the path.** From the comparator's match to the task's first instruction in
decode: the match (1 cycle), the selection (1 or 2), the trap's jump and fetch (about 3).
The guess is 5 to 8 cycles when the core is idle, against 478, with a few more when a
running task must finish an instruction (a division, an APB write of 4 cycles). The
round (268), the driver (49), the entry and exit (56) and the switch (100) all go. The
figure is a guess until the RTL exists, but the order of magnitude is structural: no
instruction of a kernel runs on the path.

Other effects, perhaps worth more than the cycles:
- **Determinism.** The latency no longer depends on the number of tasks or on the queue's
  order. The worst case of today's round, the wrap, does not exist.
- **A proved bound (idea 39) becomes tractable.** With no software on the path, "a
  pending slot with the earliest deadline and interrupts enabled reaches its entry within
  N cycles" is a property of the RTL alone, which a bounded model check can prove with
  the tools Hazard3's assertions already use.
- **Dual core.** Give each core its controller: core 1, where "no kernel runs" today
  (Escapement's `docs/architecture.md`), gets EDF with no kernel code, and a signal across cores is a
  write to the other core's "pend" register.
- **Energy.** The core knows the next arrival, so the idle sleep until it (ideas 16, 30)
  needs nothing armed.

**Measuring.** `LatencyPico2` keeps its source, since the API is kept. The bench needs
two changes in `tb.cpp`: the profile window must open at the in-core match rather than
at TIMER0's alarm, and the calibrated TIMER0 model stays for images of the old kernel,
which must still count 478.

Verification has an unusual answer here: **the C kernel is the specification.** The
bench is C++; link the host build of `EscapementHard.c` (`test/host`) into it as a
golden model, feed it the same task set and the same times, and compare at every release
and every end which task runs. `tools/differential.py` already does this between
kernels.

First experiment, with no RTL change at all: the "Sloth floor". Build an image in which
the task is the handler of TIMER0's alarm, on the Hazard3 as it is. It measures what
tasks-as-interrupts gives on stock hardware; the expectation is 60 to 70 cycles (entry 26 plus the
dispatch). The distance from 478 to that is what the kernel's bookkeeping costs; the
distance from that to 5-8 is what windows and the in-core time base add. Second
experiment: the controller with 4 slots, EDF, periodic tasks only, checked against the
C kernel.

**Risks, hardest part.**
- Semantics, not gates. Ties must match the kernel exactly (`<=` in both `TestKey`
  functions puts the newcomer first), as must simultaneous arrivals, overruns, the
  event-driven tasks' "not before the previous deadline" rule, live creation and
  deletion. Each is small; together they are the kernel.
- The verification capital of Escapement (host tests, mutants, model checks, coverage)
  is about the C code this replaces. The golden-model bench recovers part of it; the
  rest must be rebuilt for RTL.
- A fixed number of slots. 16 or 32 is plenty for a microcontroller, but it is a limit
  the software kernel does not have.
- The power-aware kernel chooses a speed at every round; it needs a hook (a low-key trap
  on each scheduling event) or idea 5.
- Area: the guess is one to three thousand LUTs for 16 slots, of the order of the core
  itself. (Measured since: 6,283 LUT4 for 8 slots, 12,066 for 16;
  [results.md](results.md#the-unit-alone-by-number-of-slots).)

---

## 3. The alarm that does not surprise: anticipated release

**The idea.** Every core treats a timer interrupt as an asynchronous surprise. It is the
one interrupt that is not: the core holds the arrival times (idea 2), so it knows a
release is due at T many cycles ahead. Let it prepare: at T minus k, where k is the
dispatch latency, it stops issuing new instructions of the running task, wakes its clocks
if it sleeps, and starts the jump, so that the task's first instruction executes at
cycle T exactly. The release latency is zero and so is its jitter.

**Why it is unusual.** PRET machines have instructions by which a *program* waits for a
time (`delay_until`, the list's ideas 16 and 38). Here the *interrupt controller*
anticipates, for code that knows nothing of it. No core is known that enters an
interrupt early so that the handler starts on time. For a control loop, sampling jitter
matters more than latency; a task released at the exact cycle, every period, is something
no microcontroller offers.

**In Hazard3.** In the controller of idea 2, a comparator on `arrival - lead` beside the
one on `arrival`. In `hazard3_csr.v`, the early match drives `trap_enter_soon`, which
already blocks the issue of new instructions before an interrupt, and the trap is taken
when the time matches. In `hazard3_power_ctrl.v`, the early match raises `pwrup_req`, so
the wake-up handshake is over by T. The decision "will it preempt?" is taken at T minus
k from the deadline of the window on top; if that changes in between (the running task
ends, an external interrupt comes), the approach is dropped and the release is an
ordinary one, a few cycles late. A `lead` CSR sets k; zero turns it off.

**In Escapement.** Nothing beyond idea 2, except the admission test's accounting: the
preempted task loses its k cycles before T rather than after, which is the same overhead
placed earlier.

**Effect.** With idea 2 the path is 5 to 8 cycles and varies with the instruction in
flight; with this it is 0, plus or minus 0, whenever interrupts are enabled at T minus k
and nothing of higher key intervenes. Otherwise the bound is that of idea 2 plus the
length of the masked section. The wake-up from sleep, which `IdlePico2` and `SleepPico2`
pay after the alarm, is paid before it.

**Measuring.** `LatencyPico2` reads `mcycle` at its task's first instruction; the bench
knows the cycle of T. Report the difference and its spread over 30 instances, idle and
with a busy task underneath (`SuspendPico2`'s shape).

First experiment, in software, with the kernel and the core as they are, to learn
whether the idea survives contact: arm alarm 0 early by the path's length (4 µs covers
478 cycles at 150 MHz), run the round "as of T", and spin on `mcycle` at the end of
`_OSContextSwapHandler` until T minus the constant tail. In the idle case the
latency should fall from 478 to within 2 to 4 cycles of zero, the spin loop's grain. It is
only a demonstration: the spin runs with interrupts masked, and a release visible before
T confuses a round that an event raises in between. That is why the real thing belongs in
the hardware of idea 2.

**Risks, hardest part.** Proving the abort cases: every way the world can change
between T minus k and T must end in a release that is on time or late by a bounded
amount, never early and never lost. Instructions of variable length (division, bus
stalls) make k a worst case, so the core idles a few cycles before T; a small cost paid
for exactness. Two slots due at the same T must be ordered as the kernel would.

---

## 4. A reservation with a lease: LL/SC that cannot fail

**The idea.** Today an interrupt between `lr.w` and `sc.w` kills the reservation
(`hazard3_core.v`, cleared at every trap entry and exit), so every LL/SC in the kernel is
a retry loop with no bound a proof can use (`EnqueueRescheduleQueueAfterBoot`,
`EmptyRescheduleSynchronousTaskList`, the reader of the 3-slot buffer, the byte pairs of
`Escapement_Atomic.c`, which re-read and merge a word). Give the reservation a lease:
after an `lr.w` the core holds interrupts back until the `sc.w`, or for at most L cycles
(a CSR; 32, say), whichever comes first. Within the lease the SC succeeds. The interrupt
latency grows by at most L, a constant the hardware enforces, not a promise of the code.
After a lease, one instruction boundary with interrupts open must pass before the next,
so a task cannot chain leases.

On one core, a lease makes any sequence of at most L cycles atomic with respect to
preemption, so several stores inside it are a multi-word compare-and-swap for free: the
list's ideas 24, 25 and 27 in one small mechanism. Across cores the bus must take part:
the exclusive monitor (granule of 16 bytes, `docs/riscv.md`) stalls the other core's
store to a leased granule until the lease ends.

**Why it is unusual.** RISC-V only promises that a constrained LR/SC loop succeeds
eventually. Rocket, cited from memory, holds off cache probes of other cores for a fixed number
of cycles after an LR, for the same reason; no core is known that bounds interrupts the
same way and states the bound. It turns "lock-free, retries unbounded in principle" into
"wait-free in L cycles", which is the property a hard real-time kernel wants to state.

**In Hazard3.** About twenty lines: a counter in `hazard3_core.v` started by an `lr.w`
in the M stage, ORed into the `delay_irq_entry` that `hazard3_csr.v` already has;
exceptions end the lease. The cross-core half is in the bus fabric, which on the FPGA is
ours (in the bench, `tb.cpp`).

**In Escapement.** No change is needed to gain the bound. Then, optionally: the retry
loops become straight-line code; `InterruptibleINT32CAS2` and `InterruptibleMixCAS2` of
the power-aware kernel become real two-word swaps; the helping descriptors of the FIFO
queue (`FIFOEnqueueHelper`, `FIFODequeueHelper`) could be simplified, which has not been
worked out.

**Effect on the path.** None: on this path the one LL and the one SC never fail (they
cost 9 cycles of the round as calls, a matter for the compiler). Honest value: WCET and
proof, not speed. Tasks run in machine mode today, so masking interrupts around the pair
would give the same atomicity on one core; what the lease adds is a bound the hardware
keeps, use from user mode, and the cross-core case.

**Measuring.** An image that hammers a 3-slot buffer and the reschedule list under an
interrupt storm; the bench counts failed `sc.w` (a counter on `bus_dph_exokay_d`) and
the longest interrupt hold-off. First experiment: the single-core lease, failures before
and after, and `LatencyPico2` to see the latency's maximum move by at most L.

**Risks, hardest part.** Two cores. If each holds a lease and stores to the other's
granule, both stall until a lease expires, and one SC then fails: full wait-freedom on
both cores needs a rule (a fixed winner makes one core wait-free and the other
lock-free). Dual-core needs a second core in the bench, which models one.

---

## 5. Laxity as a register: budgets, and a trap before the miss

**The idea.** With idea 2 the core knows each active task's deadline and the time. Add a
budget counter per window, loaded with the task's WCET at release and counted down only
while that window is on top. The core then holds, for the running task, its laxity:
deadline minus now minus budget left. Two traps follow. *Budget exhausted* names the
culprit the cycle it exceeds its WCET. *Zero laxity* fires at the first instant a
deadline cannot be met any more, before it is missed.

**Why it is unusual.** It combines the list's ideas 13, 29 and 32; the new part is the
zero-laxity trap, and that the accounting is exact by construction. Today an overrun is
seen only at the task's next release (`_OSTimerInterruptHandler` finds the instance
unfinished), up to a period late, and the charging of time is delicate: the long
comments on #107, #121 and #123 in `UpdateWork` are about which task to charge for the
context switch. Hardware that charges whichever window is on top, each cycle, has no such
question.

**In Hazard3.** Per window, a down-counter and a comparator, in the controller of
idea 2; two trap causes; CSRs to read budget left, laxity, and cycles used (the WCET
measurement that `ESCAPEMENT_MEASURE_WCET` refuses on RISC-V today). Under DVFS the
counter steps by the current speed's ratio.

**In Escapement.** Hard kernel: the overrun hook is called on the budget trap.
(m,k)-firm kernel: an optional instance can be admitted on the measured slack, and
dropped by the zero-laxity trap of a mandatory one rather than by a conservative test.
Power-aware kernel: `UpdateRemainingWork` and `LastRemainingWorkUpdate` are replaced by
reading a CSR. Whether DRA's simulated schedule
(`DRASimUpdateElapseTime`) can be fed from these counters alone has not been checked;
that is an open question, not a claim.

**Effect on the path.** None on the 478 cycles. On energy, be careful: slowing the clock
without lowering the voltage saves nothing over running fast and sleeping, so this gives
the DVFS kernel better inputs, not savings by itself.

**Measuring.** The bench checks that the counters of all windows plus the cycles outside
any task sum to `mcycle`. First experiment: an image whose task overruns on purpose; the
cycle of the budget trap against the cycle at which today's kernel calls `Overrun`.

**Risks, hardest part.** It depends on idea 2. The WCET given to the kernel becomes a
value the hardware enforces, so a pessimistic one now traps where it was harmless.

---

## 6. A flight recorder whose tape plays back in the bench

**The idea.** The bench reproduces the chip within 1.5 cycles. Turn that around: have
the core log every source of non-determinism (the cycle and cause of each interrupt
entry, the value of each read from a peripheral) to a trace port. That log is then a
complete description of the run. Feed it to the CXXRTL bench and a failure seen on the
board after an hour replays, cycle for cycle, with every signal visible.

**Why it is unusual.** Record and replay is common for software and for big
processors; for a microcontroller core with a calibrated cycle-accurate model of itself,
none is known. It is the list's idea 31 with a different aim: not to observe the
scheduler but to make the board's soak tests (`SoakPico2`, `tools/endurance.sh`) as
debuggable as the host's. Ideas 2 and 3 make the log small, since most interrupts become
releases at times the core already knows.

**In Hazard3 and the bench.** A small trace unit beside the debug module: an entry at
each `trap_enter_vld && trap_enter_rdy` for an interrupt (cycles since the last entry,
cause) and at each data-phase read outside the SRAM. In `tb.cpp`, a `--replay FILE` mode
that injects them. Escapement does not change.

**Effect.** None on the path. It serves verification, and the proof of idea 2.

**First experiment.** In the bench alone: record a run of `LatencyPico2`, replay it, and
require the same `mcycle` at every task start.

**Risks, hardest part.** Completeness: one missed source and the replay diverges
silently, so the replay must check itself (a hash of the PC at each entry). Two cores
need the bus interleaving to be reproducible, which a single clock gives. The volume of
peripheral reads may need a fast port.

---

## How the cycles would fall (estimates of 2026-12-12)

| Core | Alarm to task | Status of the figure |
|---|---:|---|
| Hazard3 as on the RP2350 | 478 | measured on the bench (475 on a second image) |
| Cortex-M33 of the same chip | 371 | measured on the Pico 2 |
| + idea 1, the kernel unchanged | about 360 | guess, from the profile's stretches |
| "Sloth floor": the task as the alarm's handler, stock core | 37.7 | measured on the bench, 2026-12-12 (`sim/rp2350/sloth`); guessed 60 to 70 |
| + idea 2 | 5 to 8, constant | guess, structural; measured since: 22.0 |
| + idea 3 | 0, no jitter, in the common case | by construction, to be shown; measured since: 8.3 |

## Ranking

The order proposed then. Since then ideas 1 and 2 were built together, then 3, then
the budgets of 5.

**Build first: idea 1, the context stack.** It is self-contained, it leaves the portable
kernel untouched, the existing images and the existing bench
measure it with no change, it is worth about 120 cycles by itself (parity with the
Cortex-M33), and ideas 2, 3 and 5 all stand on it. Before any RTL, spend a day on the
two software experiments, the Sloth floor (idea 2) and the early alarm (idea 3): they
cost nothing and say how much is at stake.

Then, in order: 2, then 3 (a small addition once 2 exists), then 5. Idea 4 is
independent and small; do its single-core half whenever a proof of the lock-free
structures is wanted. Idea 6 is independent too, and would pay for itself during the
verification of idea 2.

**The most exciting: idea 2, tasks as deadline-ordered interrupts.** It is the one that
makes this core something no other is: a processor in which EDF is not a program but the
way interrupts are arbitrated, possible only because Escapement shares one stack. It
takes the path from 478 cycles to a handful, removes the worst case along with the
average, opens the way to a proved bound and to the exact release of idea 3, and it uses
the C kernel twice: as the thing it replaces and as the specification it is checked
against. It is also the one that changes the kernel most, and whose difficulty is in
semantics and verification rather than in gates.
