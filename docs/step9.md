# Step 9: all of Escapement on the core's scheduler, a design study

Written 2026-12-17 from Escapement `main` a2e4716 and escapement-core `integration`
c187de2, after a review whose findings were each checked again in the code. Nothing
was built or run for it: what is marked *estimate* or *inferred* is a reading of the
code, to be measured. `E/` is Escapement, `C/` escapement-core. The line numbers are
those of these two commits.

What has been done since is in [ROADMAP.md](../ROADMAP.md), step 9; the decisions
are in section 6. On 2026-12-22 the maintainer made the windows, the budgets and U-mode,
"later" below, a step of their own: step 10, with the removal of `sw/edf/Escapement.h`
that follows them, once the Forth here runs on the target. That was done on 2026-12-25:
the kernel of `sw/edf` stays, as the core's test kernel, with a header of its own.

The goal (C/ROADMAP.md, step 9, item 2): a target in Escapement that keeps its API
whole and gives only the scheduling to Xh3edf; then `C/sw/edf/Escapement.h` goes.

## 1. Where the target lives

The scheduler is in the kernel, not the port: `E/Escapement/EscapementHard.c` owns
the queues and the timer handler (:759-899). A port alone cannot hand it to the core.

| Option | For | Against |
|---|---|---|
| A. `EscapementHard.c` under a macro | one copy of the shared code | `#if` through `OSEndTask` (:582), the handler (:759), live tasks (:433-543), suspension (:1097-1130); every hard image to prove identical at each PR; mutants in lines the six host builds do not compile |
| B. A fourth kernel file | `EscapementHard.c` untouched; mutants and coverage of its own | a fourth copy of the shared code, 735 lines (:970-1042, :1293-1954); a fix goes to four files |
| C. A port only | no kernel change | impossible |
| D. The shared code moved to one included file first | no copy | changes three kernels and `check_shared.py`; a subject of its own |

**Recommendation: B.** D is recorded as due before any fifth variant (a DM or a soft
kernel on the unit), so that a fifth copy is never made.

New files:

- `E/Escapement/EscapementHardXh3edf.c`, under `ESCAPEMENT_VERSION_HARD_XH3EDF`. It
  includes `EscapementHard.h` unchanged: same prototypes.
- `E/Escapement/RISC-V/Escapement_Xh3edf_a.S` (vector table, claim handler, end of a
  task, overrun entry), `Escapement_Xh3edf.h` (CSR numbers, `EDF_IRQ_BASE`, slot
  count, **and the commit of escapement-core they were read from**), and
  `Escapement_Xh3edf_Timer.c` (section 3, "The timer").
- Examples: the Pico 2's directory, `make ARCH=riscv KERNEL=XH3EDF`; escapement-core
  passes `LINKERFILE` and `B` as its `port` target does (C/sw/edf/Makefile :219-221).

**Shared files that change**, each under `#ifdef`, each image compared with `main`'s
(`objcopy -O binary`, `cmp`, Arm and RISC-V variants):

- `pico2/Escapement_Config.h` :56-57 defines `ESCAPEMENT_VERSION_HARD` whenever SOFT
  and PA are absent: it must not under the new macro.
- `CORTEX-Mx/Escapement.h` :64-72 picks the kernel's header and stops otherwise: a
  branch for the new macro, to `EscapementHard.h`.
- `RISC-V/Escapement_RISCV.c`: `_OSIOHandler` (:110-130) calls
  `_OSSoftTimerInterrupt`, which this target does not have; `_OSResetHandler`'s `mie`
  (:101) and vector table (:85).
- `RISC-V/Escapement_RISCV.h`: `_OSIRQSetPriority` (:121-126), section 3.
- The Pico 2's Makefile: `KERNELS` (:186), `COMMON` (:208-219, the new objects only
  under the option, `Escapement_Timer.o` replaced there), `LIVE` under `ARCH=riscv`
  (:67-75), `Options.mk` refusing the option without `ARCH=riscv` and refusing
  `SCHEDULER=DEADLINE_MONOTONIC_SCHEDULING` with it (#92).

**Tools that must learn the target:**

- `tools/check_shared.py` `KERNELS` (:33-34), from the PR that brings the shared
  sections (section 5).
- `tools/check_order.py`: any object defining `OSEndTask` is held to the zombie,
  no-save and head stores (:857-879, `TASK_RULES` :422), and the CI gives it every
  `Escapement[A-Za-z]*.o` (build.yml :133-138). The new object fails as it is. The
  tool gets this kernel's own rules (the mask before the enqueue in
  `OSSuspendSynchronousTask`), accepts the object before it has buffers, and
  `check_order_mutants.sh` gets a mutant for each rule.
- `tools/cppcheck.sh` (:32, :44), `analyze.sh` (:27-30), `clang_check.sh` (:27-30):
  they name the three kernel files and build `-DESCAPEMENT_VERSION_$kernel`.
- `tools/check_prerequisites.sh` (:78) and `check_options.sh`: the Pico 2's variants.
- `tools/mutants.py` (:60-67), `coverage.py`, `differential.py` (section 4).

## 2. The API, function by function

Software state: one record per slot (entry, argument, overruns, kind, event queue,
live state), a static array of `OS_XH3EDF_SLOTS`. No TCB, no ready or arrival queue,
no soft timer interrupt, no MSI context switch, no alarm 0 or 1. Each access to a
slot's registers is `EDFSEL` then the register, interrupts masked (C/sw/edf/edf.c
:32-49). **Before the start no call touches the unit**: creations only fill records.

| Function (EscapementHard.h) | On this target | Semantics |
|---|---|---|
| `OSStartMultitasking` :156 | see "The start" | same |
| `OSMalloc` :170 | unchanged (`Escapement_Port.c` :166) | same |
| `OSCreateTask` :187 | a record; at the start `EDFPER`, `EDFDL`, `EDFARR`, `EDFCFG` | **changed**: FALSE with no slot left, and for a period of 2^31 ticks or more (edf.c :28; 2^46 today, header :179) |
| `OSEndTask` :193 | software, then `EDFDONE` in the handler | same: does not return |
| `OSCreateTaskLive` :218 | after the start, masked: a pool slot, `EDFPER`, `EDFDL`, `EDFARR`=`EDFTIME`, `EDFCFG`=1; before, a record | released at once, with no handler pass |
| `OSDeleteTaskLive` :229 | masked: `EDFCFG`=0 (C/docs/ideas.md :284-286) | **changed**: the slot is free once `active` falls, not at the next release; no overrun counted after the delete |
| `OSSetOverrunHook`, `OSGetOverruns`, `OSGetTaskOverruns` :255-263 | the MTIP handler reads `EDFOVR` (edf.c :183-224) | two overruns a few cycles apart count as one (C/docs/edf.md :144-147) |
| WCET, TRACE | refused, as on RISC-V today (`Escapement_RISCV.c` :33-38) | later, from `EDFMAX` |
| `OSCreateEventDescriptor` :309 | unchanged, shared code | same |
| `OSCreateSynchronousTask` :324 | a slot, `EDFPER`=0, `EDFDL`=workload | FALSE with no slot left |
| `OSSuspendSynchronousTask` :330 | masked: enqueue on the event; if a signal was pending, `EDFREL` own slot; then the end of the task | same |
| `OSScheduleSuspendedTask` :361 | `DequeueEventTask` (:1024), then `csrw EDFREL, slot` | same on core 0; see "Core 1" |
| `OSSetISRDescriptor`, `OSGetISRDescriptor` | unchanged, lines below `EDF_IRQ_BASE` | same |
| FIFO queues, slot buffers | unchanged, shared; `OSWriteBuffer` signals through `OSScheduleSuspendedTask` (:1835-1836) | same |
| `OS*_LL`, `OS*_SC` | unchanged | same |
| Timer events, UART, `OSLaunchCore1`, core queue | unchanged drivers | two clocks, section 3 |
| `_OSGetActualTime` | `EDFTIME & 0x3FFFFFFF`, in `Escapement_Xh3edf_Timer.c` | what the examples expect: arrivals at multiples of the period from 0, a clock that goes round at 2^30 (`SoakPico2.c` :296-312; `LiveTasksPico2.c`, `Since`) |

**The handler** is a new one, sw/edf's shape (C/sw/edf/edf_a.S :94-169), not
Escapement's with a test added. Escapement's external handler
sets `meicontext.clearts` (`Escapement_RISCV_a.S` :135-139), which clears `mie.mtie`
and `mie.msie` until the outermost handler returns. Tasks run inside the handler
here, so MTIP, the overruns, would be masked while any task runs: the hook would run
only at idle and a stop would not stop. The new handler reads `meinext` with
`csrrsi ..., 1` only and saves `meicontext` plainly (edf_a.S :127, :133). A line of
`EDF_IRQ_BASE` or above claims (`EDFNEXT`); another goes to the device's handler.

**MTIP is outside Xh3irq's levels.** With MTIE kept, the overrun handler preempts
tasks and device handlers alike, and its hook runs with interrupts off: the header's
"short and wait for nothing" (:250) holds more strictly. Stated in the API's page.

**The start.** Escapement's time starts after `f`, when the idle task first runs
(:332-341; `Escapement_Timer.c` :276-282). The unit releases an armed slot whose
arrival has come whether enabled or not (C/hazard3/hdl/hazard3_edf.v :310), and a
second arrival sets `EDFOVR` (:318-320). So: build the event queues (:1261-1271);
check the slot count; set the lines' priorities; `EDFTIME`=0; call `f`, interrupts
masked (header :154), the time stopped; then arm every periodic slot, the pool's
created so far included, at arrival 0; then write `EDFCTRL`; enable MEIE and MTIE;
unmask; idle. The review asks "arm, call `f`, start"; arming after `f` gives the same
guarantee and arms a live task created before or in `f` once only. A signal from `f`
works: `EDFREL` does not need the enable (hazard3_edf.v :235-241, *inferred*).

**`OSEndTask` does not return** (header :190-192). The handler does what the context
switch does when it starts a task over another (`Escapement_RISCV_a.S` :210-217):
before its first claim it pushes the previous `_OSStackBasePointer` and s0 to s11
and stores `sp` there. `OSEndTask` masks, loads `sp` from it and jumps to the
handler's end of task: `EDFDONE`, then claim again. A task that returns faults
(`_OSTaskReturned`, :181). 13 stores and 13 loads an entry.

**The differences of ideas.md :227-232.**

- *SIGNAL per event.* Resolved in software: the kernel keeps Escapement's queue per
  event and its marker (:1000-1024). A signal with a task waiting dequeues it and
  writes `EDFREL`. A task that suspends enqueues itself; if the marker was there
  (:1128) it writes `EDFREL` for itself while active, which the unit keeps and makes
  at `EDFDONE` (hazard3_edf.v :235-240, :335-338). A task is dequeued once an
  instance, so one `EDFREL` at most reaches a slot between two instances. The review
  confirms the argument; `test/model/suspend.py`, adapted, must too.
- *Order of releases made together.* Documented. Escapement serves a LIFO list in one
  pass (:1180-1222); the unit makes one a cycle, `EDFREL` or `EDFDONE` first, then
  the lowest waiting slot (:253-254). The server's deadlines are swapped; the bound
  is the same.
- *Ties.* `EDFCTRL` bit 1: an arrival with the running task's deadline preempts, as
  `<=` (:938). Between ready tasks of equal deadline the unit takes the lowest slot
  (hazard3_edf.v :163-174), Escapement the last arrived: documented; slots go in the
  order of creation.

## 3. Limits

- **Slots.** A creation past the last slot returns FALSE. `OS_XH3EDF_SLOTS` above 8
  is refused at build time. At the start, before any slot is written: select slot
  N−1, write a non-zero `EDFDL`, read it back, clear it; select slot N, write, read
  0. (`EDFSEL` itself reads back its low bits whatever is written, hazard3_edf.v
  :458; it is the slot registers that read 0, :459-463.) `SoakPico2` uses exactly 8
  (`SoakPico2.c` :251-260): none to spare. `LiveTasksPico2` uses 5.
- **Priorities.** 8 slots use lines 0 to 7 at priorities 0 to 7 (edf.c :238-244);
  devices must sit at 8 to 15. `_OSIRQSetPriority` maps level n to 15 − n; on this
  target it stops at 8, so levels 7 to 14 fold into one. The levels used today are 1
  and `TIMER_PRIORITY`.
- **Live slots.** Refusals ("not from the pool", "already asked", "not yet
  released", `EscapementHard.c` :484-493) need a state per slot in software. A slot
  is reused only once its `active` flag has fallen, since a ready instance survives
  `EDFCFG`=0 (:354), and its stale `EDFOVR` bit is cleared first, or the deleted
  task's overrun is charged to the new one (*inferred*). `LiveTasksPico2`'s criteria,
  now read (:24-112): instances late or early against `Due`, ghosts, wrong answers,
  more than four distinct handles, fifth workers. None counts when a block comes
  back; the four records give four handles. *Inferred* to pass; the manager's exact
  counts will differ from the software kernel's.
- **The idle task** is no slot: `_OSSleep()` with `_OSIdleHook`
  (`RP2350/Escapement_Processor.h` :106-114), the stack reset first. *Not checked*:
  that `wfi` wakes on the unit's lines.
- **The timer.** `_OSInitializeTimer` is what starts TIMER0's tick generator and sets
  `DBGPAUSE` (`Escapement_Timer.c` :217-232); `OSInitTimerEvent` only releases the
  reset (`Escapement_TimerEvent.c` :116-121). Timer events and `SoakPico2` need the
  tick. `Escapement_Timer.c` also defines `_OSGetActualTime` (:286) and
  `_OSAlarmTime` (used at `TimerEvent.c` :190), and `check_shared.py` compares its
  functions with the RP2040's, which forbids an `#else` inside them. So the target
  links `Escapement_Xh3edf_Timer.c` in its place: `_OSInitializeTimer` (reset, tick,
  `DBGPAUSE`, no alarm of the kernel), `_OSGetActualTime` on `EDFTIME`,
  `_OSAlarmTime`. `Escapement_Timer.c` does not change. The start always calls
  `_OSInitializeTimer`.
- **Two clocks.** `EDFTIME` schedules, TIMER0 times the events. They agree in rate
  only when a tick is TIMER0's microsecond: on the bench at 150 MHz and in `soc_sim`
  with `--tick-cycles 150` (C/fpga/soc_sim.cpp :889-893), not on the board, where a
  tick is 8 us. TIMER0 is not retuned there: the examples' constants are
  microseconds. The examples that compare the two clocks stay off the board's list.
- **Core 1.** The CSRs are per core. `OSScheduleSuspendedTask` on core 1 would
  dequeue the task and write core 1's `EDFREL`: the task lost without a sign
  (*inferred*). E/docs/api.md :453-456 already forbids an event between the cores;
  under `DEBUG_MODE` the call stops on `mhartid` != 0. Core 1's unit stays unused.
- **No event-driven task is ever deleted**: `OSDeleteTaskLive` takes the periodic
  pool only (:478-498). The `EDFCFG` bit that clears `pending` and `signal`
  (ideas.md :287-291) is not needed here.
- **U-mode, later.** Every call that reaches the unit is a CSR access or a mask of
  `mstatus`, illegal from U-mode (C/docs/xh3edf.md, "Access from U-mode"),
  `OSWriteBuffer` included through :1836. Those calls will need a system call inside
  them; the shared code will not change.
- **Not in the first version**: DM, WCET, TRACE, FLASH, the soft and power-aware
  kernels, budgets, U-mode, windows.

## 4. Building and checking

**In Escapement.**

- The CI's job `riscv` (build.yml :88-129) builds the variant and its rebuild.
- **A host model of the unit** in `test/host`: the kernel reaches the unit through
  two macros, which on the host call a C model; a dispatcher in C stands for the
  handler, as `longjmp` stands for the end of a task (`test_scheduler.c` :539-604).
  Builds `xh3_edf`, `xh3_edf_live`. The model's time is in ticks, so it must say what
  "the same cycle" is: on a tick, periodic arrivals and waiting slots, lowest first,
  then the kernel's writes in the order of the calls. An `EDFREL` written in the
  first cycles of a tick while two slots wait can come between them on the core; the
  model does not show that, `C/tools/check_edf.py` on the RTL does.
- `tools/differential.py` is **adapted**: `instances()` fixes an order at one instant,
  the deferred release first, then signals by task number (:321-336). For this build it
  takes the unit's: the waiting slots, lowest first, then signals in the order written.
  It then covers the kernel's C and the model, not the RTL, the assembly, the
  one-cycle-old selection, the masking or the cycles. Its check that the timer
  interrupts only at a release (:34-35) is off for this build.
- `tools/mutants.py xh3`: the 735 copied lines are mutated once, in the PR that
  brings them, then `--only` on changed lines. The equivalents file names its kernel
  in each line (`"kernel": "pa"`), so those of the copied code are declared again
  for `xh3` (*inferred from the file's first lines*).
- Not possible: Renode (E/docs/riscv.md, "On the board") and the board CI, no Pico 2
  having the unit. **The target's instrument is escapement-core.**

**In escapement-core.**

- `sim/unit` held one bench, `tb_edf_halt.v`. The cross-check of the host model needed
  **a new bench** that drives the unit with a script of CSR accesses, the same script
  run through the C model: `tb_edf_script.v`, which `tools/xh3edf_replay.sh` runs
  (docs/verification.md, "Escapement's model of the unit").
- `make -C sw/edf target` builds Escapement's examples with `KERNEL=XH3EDF`, and
  compares `Escapement_Xh3edf.h`'s numbers with `hazard3/hdl/hazard3_csr_addr.vh`.
- `tb-edf`: `LatencyPico2`; sw/edf's checks rewritten on Escapement's API
  (`CheckEDF`, `CheckTies`, `CheckTBS`, `CheckOverrun`), replayed to the cycle.
- `soc_sim`, with the criteria of the software port (C/docs/results.md :368-376):
  the `ARCH=riscv` list (Makefile :245-248) less `LitmusPico2`, plus
  `StackGuardPico2` and `LiveTasksPico2`. Those two do not compile for RISC-V today:
  both write `VTOR` (`StackGuardPico2.c` :30, `LiveTasksPico2.c` :118) and neither
  is in the list. Their sources are ported first, the Arm images identical. *Not
  checked*: that the SoC answers the PMP registers `StackGuardPico2` needs.
- The board: `LatencyPico2` and an hour of an example without timer events, **with
  the maintainer's agreement each time**.
- **Before a merge.** From PR 3 on, each PR is run from its branch on `tb-edf` and
  `soc_sim` before the maintainer is asked to merge: `deps.mk` warns, without `STRICT`, on
  a ref other than the pin (:14, :31-36). The pin moves after the merge.

**The latency expected.** On the simulated SoC, `LatencyPico2`: sw/edf 43.0 without
windows, 23.0 with; Escapement's port 460.0 (results.md :168-171). This target
without windows is 43.0 plus the instructions counted above, *estimate* 60 to 65,
good to a few cycles at best: placement alone moved `LatencyEDF` from 40.0 to 43.0
(results.md, "On the SoC"). The gate: under 100 cycles, the figure published as
measured. Not comparable with a simulated SoC: the soft kernel's 573.0, measured on
the board only, and `SuspendPico2`'s 555, a Pico 2's figure (E/docs/riscv.md).

## 5. The pull requests

Each on a branch, one subject, passing alone, opened and merged with the maintainer's
agreement. **Each writes its own documentation**: the API's differences in
`docs/api.md`, the page of the target, `docs/roadmap.md`, and the figures measured
before its merge. There is no documentation PR. An issue first holds this plan.

| # | Escapement | Review | escapement-core |
|---|---|---|---|
| A | `StackGuardPico2` under `ARCH=riscv`, software kernel | standard; `board/pico2` | none |
| B | `LIVE=4` and `LiveTasksPico2` under `ARCH=riscv`, software kernel | deep (Makefile); `board/pico2` | the software figure of live tasks, later |
| 1 | The host model of Xh3edf and its tests, the order within a tick defined; `differential.py` learns that order | standard | the unit's vector bench; the model's script run on both |
| 2 | `EscapementHardXh3edf.c`: periodic tasks, overruns, start, idle, **without the shared sections**; the selection headers; `xh3_edf` on the host; `mutants.py`, `coverage.py`, `cppcheck.sh`, `analyze.sh`, `clang_check.sh`, `check_order.py` know it | deep, mutants | none |
| 3 | The RISC-V layer: the handler, the timer file, `KERNEL=XH3EDF`, `Options.mk`, `check_options.sh`, `check_prerequisites.sh`, the CI's build; the core's commit recorded; images identical elsewhere; `NOTICE` | deep | from the branch: `make target`, `LatencyPico2`, `TaskLEDPico2`, `StackGuardPico2`; after the merge, the pin |
| 4 | Event-driven tasks and the shared sections together: the file joins `check_shared.py`; buffers and queues; `check_order.py`'s buffer rules and mutants; host `events`, `suspend*`, `test_ipc`; `suspend.py` | deep, mutants (the copied lines once) | from the branch: `IPCPico2`, `SuspendPico2`, `TestTimerEventPico2`, UART, `SoakPico2`, the two-core examples; `CheckTBS` |
| 5 | Live tasks; `LIVE=4` with `KERNEL=XH3EDF`; `xh3_edf_live` | deep, mutants | from the branch: `LiveTasksPico2`; the board, with agreement |
| later | Windows, budgets, U-mode, one PR each | deep | sw/edf's checks move over; **last: `sw/edf/Escapement.h` removed** |

Why PR 2 passes alone: the shared sections need `OSScheduleSuspendedTask` and the
event FIFO to link, and `coverage.py` wants their lines run. Both come with PR 4, so
the file joins `check_shared.py` there, not before. Until PR 4 the target builds the
examples with periodic tasks only.

`ESCAPEMENT_REF` (C/sw/deps.mk) was v0.2.0, four commits behind `main`, on 2026-12-17;
it was 933e71e from 2026-12-22, then 47c28b0 from 2026-12-24, whose images of the
port are v0.2.0's, where v0.2.0 builds them too, and is c75fe12e since 2027-01-02, whose
images are 47c28b0's, where 47c28b0 builds them too ([results.md](results.md)). Each move of the pin moves the software reference: 460.0 and
573.0 are measured again at the new pin, or marked as v0.2.0's.

## 6. Decisions

**Settled by the review and the code:**

- The event-delete bit of `EDFCFG` first: no. No call deletes an event-driven task.
- 8 slots, refused above at build time.
- Timer events stay on TIMER0, which is not retuned on the board.
- `differential.py` is adapted to the unit's order.
- `sw/edf/Escapement.h` goes last, after windows, budgets and U-mode.
- The name: `KERNEL=XH3EDF`, `ESCAPEMENT_VERSION_HARD_XH3EDF`. The examples take the
  hard API in their `#else` (`SoakPico2.c` :199-211) and need no change for it.

**Decided by the maintainer on 2026-12-17**, each as recommended:

1. **A fourth kernel file (B)**, with D due before a fifth variant.
2. **`OSEndTask` a real call that does not return**: an estimated 15 to 20 cycles of
   460. `return`, as in sw/edf, would break "any code after the call is never
   executed" for a call made from a helper.
3. **Experimental in a release**, outside the 8 h of endurance until the ULX3S is a
   bench platform. This needs an exception in `E/CLAUDE.md`, "Before a release", item
   3, which asks 8 h for each kernel on each platform it runs on, written in the PR
   that makes the target; the release's images leave the target out or mark it
   (*`release.yml` not read in detail*).
4. **The live-task differences** (slot free at the end of the instance; no overrun
   counted after a delete) accepted and documented.
5. **PRs A and B first**, the two examples on the software RISC-V kernel, checked on
   the Pico 2 and giving the software reference.
6. **What comes from `sw/edf`** (Apache 2.0, same author) relicensed under
   Escapement's terms by its author; the handler's pico-sdk notice stays.

### What was done otherwise

Found on 2026-12-21 (#4) and checked against Escapement's main of 2026-12-22:

- Section 1: `Escapement_Xh3edf_Timer.c` is in `E/Escapement/RISC-V/RP2350/`. Sections 2
  and 3: the count of slots is `XH3EDF_SLOTS`.
- Section 2, *Ties*: of two tasks of one deadline released together, the hard kernel
  runs the one created first, the unit the one of the higher slot, so the one created
  last (Escapement's `docs/api.md`, "On escapement-core's Hazard3").
- Section 4: `sw/edf`'s checks of the schedule and of the overruns came over the
  target only on 2026-12-24 (`make -C sw/edf checks`), and the target first ran on the
  ULX3S in the night after (results.md, "On the board"). Before, the model's scripts were
  replayed on the unit instead, its rule of ties among them; they do not run the
  target's own handler.
- Section 4, *Before a merge*: a run on `tb-edf` is reported for PR 3 alone, those on
  `soc_sim` for each.
- Section 6: `sw/edf/Escapement.h` goes once the Forth here is on the target too, as it
  is built on that file (`sw/forth/platform_core.c`).

## 7. Review findings not taken

None is refused. Two are taken with a difference, one could not be checked:

- *The start's order*: "arm, call `f`, start the time". Taken as "call
  `f`, arm, start the time" (section 2): same guarantee, and a live task created
  before the start or in `f` is armed once.
- *Mutants of the copied lines*: the review asks only that it be
  said. Section 4 says: run once in PR 4.
- *`release.yml` must leave the target out*: the file was not read in detail; kept
  as a condition of decision 3.

## 8. Risks and size

- **Three descriptions of the unit**: the RTL, `check_edf.py`'s model, the host
  model. The vector bench is what ties the third to the first.
- **No board in Escapement's CI**: the run from the branch before each merge is the
  gate, done by hand in another repository; it can be forgotten.
- **Four copies of the shared code**, and their equivalents declared twice.
- **The numbers live in two repositories** (CSR addresses, `EDF_IRQ_BASE`, slots):
  the recorded commit and `make target`'s comparison only detect a drift.
- **Masked sections**: every slot access; live create and delete the longest. Not
  measured (ideas.md :167-171).
- **MTIP above everything**: a long overrun hook now delays device handlers too.
- **Stack**: 144 bytes a nesting level without windows, as the software port.
- **Each move of the pin** invalidates published figures until measured again.
- **Not checked**: `wfi` on the unit's lines; the SoC's PMP for `StackGuardPico2`.

**Size, estimate.** Escapement: the kernel's own part 450 lines and 735 copied;
assembly 220; the timer file, headers and `Escapement_RISCV.c` 160; host model 300,
glue and test modes 450; `differential.py`, `check_order.py` and its mutants 200;
Makefile, options, CI and the four scripts 200; the two examples 60; documentation
250 across the PRs. About 2,300 lines written. escapement-core: the vector bench
200, the `target` rule and the comparison 80, four checks rewritten, documentation:
about 700. With the repository's rules (three review runs on kernel and port,
mutants, images compared, each PR run on the core before its merge), PRs A to 5 are
about four to five weeks, PR 4 the longest; the extensions and the removal of
`Escapement.h` are not in that figure.
