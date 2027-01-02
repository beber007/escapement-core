# Verification

How escapement-core was checked: what each check does, what it covers, what it does
not, and what the checks themselves missed at first. The figures the checks produced
on the board are in [results.md](results.md#on-the-board);
[CONTRIBUTING.md](../CONTRIBUTING.md) says which checks to run after a change.

- [The layers](#the-layers)
- [The schedule against EDF](#the-schedule-against-edf)
- [Overruns](#overruns)
- [Budgets](#budgets)
- [The registers across preemptions](#the-registers-across-preemptions)
- [U-mode](#u-mode)
- [The unit under a debugger's halt](#the-unit-under-a-debuggers-halt)
- [Mutants](#mutants)
- [What the checks missed at first](#what-the-checks-missed-at-first)
- [The SoC](#the-soc)
- [The board](#the-board)
- [Not verified](#not-verified)

## The layers

| Layer | What it checks | With |
|---|---|---|
| The bench against silicon | the model of the RP2350's bus gives the Pico 2's cycle counts within 1.5 | five measurements, [results.md](results.md#calibration-of-the-bench) |
| The schedule | every start, end and deadline against a model of EDF and of the server, to the cycle | `sw/edf/CheckEDF.c`, `tools/check_edf.py` |
| The same over Escapement's kernel | the schedule, the server, the ties and the overruns, that kernel in place of `sw/edf`'s, on the simulated SoC | `make -C sw/edf checks`, [sw/edf/README.md](../sw/edf/README.md#escapements-own-port) |
| Overruns, budgets | the unit's and the kernel's handling, as Escapement's | `CheckOverrun.c`, `CheckBudget.c`, their checkers |
| U-mode | the core's side, the kernel's side, the PMP on the SoC | `UmodeCheck.S`, `CheckUser.c`, `UpmpCheck.S`, `tools/check_umode.py` |
| The checks themselves | 62 injected faults, each of which a check must catch | `tools/edf_mutants.sh` |
| The unit under a halt | the time and the counts stop with the core | `sim/unit/tb_edf_halt.v` |
| A slot's releases cleared | `EDFCFG` bit 5 leaves no release to a deleted slot | `sim/unit/tb_edf_clear.v`, `sim/unit/xh3edf/clear.txt` |
| Deadline-monotonic priorities | the order, the equals, the deadlines without a server; EDF kept without `EDF_DM` | `sim/unit/tb_edf_dm.v`, `CheckDM` and its variants |
| (m,k)-firm slots | the pattern, the waiting instances, an arrival around each order of `EDFOPT`, the charge over the handler | `sim/unit/tb_edf_mk.v` |
| Escapement's model of the unit | its scripts of CSR accesses give on the unit what they give on the host | `sim/unit/tb_edf_script.v`, `tools/xh3edf_replay.sh` |
| The SoC's shared blocks | random traffic from both cores against a model | `make -C fpga test` |
| The SoC whole, simulated | the Forth's console, the UART, the GPIO, the two cores' memory, the watchdog | `tools/check_forth.py`, `check_uart.py`, `check_gpio.py`, `check_litmus.py`, `check_soak.py` |
| The board | the same images give the same cycles on a ULX3S | [fpga/BOARD-CHECKS.md](../fpga/BOARD-CHECKS.md) |

Every image prints its results in one format on the three platforms: the bench, the
simulated SoC, and `tools/fpga_run.py` on the board. The same checker reads all
three.

Every layer but the first and the last runs without a board, in `tools/sim_check.sh`:
the injected faults only with `--mutants`, and of the SoC's scripts `check_forth.py`
alone; the others, `UpmpCheck.S` and some variants of the images are run by hand. The CI
(`.github/workflows/sim.yml`) runs it on each push to `main` or `integration` and on
each pull request, its four parts side by side, against the versions `sw/deps.mk` pins,
and builds the ULX3S's bitstream, which fails if the SoC misses its clock: on the
runner, on 2026-12-18, 2 h 38 for the checks, then in one job, and 1 h 29 for the
bitstream, its routing 81 minutes, where the Mac's takes 23, at 22.28 MHz for 18.75. The
CI runs the mutants each Monday, in seven jobs of four side by side: 4 h 23 in all on
2026-12-18, the longest job 66 minutes, every mutant caught. An
eighth takes those of `EDFCFG`'s clear and of the deadline-monotonic priorities, a ninth
those of the (m,k)-firm slots, on their unit benches. It compiles with xPack's GCC 15.2, as xPack has no GCC 16; the figures
published are from GCC 16.2.

On a branch or a pull request, the CI does not run again a job that passed there, or on
the branch it targets, with the same files and the same image of the runner: the
bitstream after a change of the documentation, the benches or most tools, the checks
after a change of Markdown or `docs/images` alone. A merge does not see what passed on
the pull request: it runs a job, unless the branch it goes to, or `main`, had passed it
on the same files. `tools/ci_inputs.sh` lists what each reads, and the CI deletes the
other files before it runs one, so that a file missing from a list fails the job. GitHub
forgets what passed after 7 days without a read, or sooner if it lacks room: the job is
then run again. The run of Mondays, which is on `main`, and one started by hand do all
the work whatever passed before, and so does a job that is run again.

## The schedule against EDF

`sw/edf/CheckEDF.c` runs six periodic tasks with deadlines no longer than their
periods. Their densities (execution time over deadline) sum to 0.99. A seventh,
event-driven task is released by the task with the shortest period. Each task logs
when it starts and ends.

`tools/check_edf.py` replays the log against EDF, to the cycle, and checks that:

- every start is the earliest-deadline instance released by then, and its deadline is
  strictly earlier than that of the task it preempts (or equal, when ties preempt);
- every deadline the unit gives, which each task logs as it starts, is the one the
  checker's own model of EDF and of the total bandwidth server gives. The checker
  decides for itself whether an event-driven release goes at once, waits, is kept or
  is lost, and checks that the unit finds the slot active exactly when its model has
  an instance not ended;
- every end is the task on top, before its deadline;
- an instance due to run starts within 120 cycles of becoming due: its arrival, or
  the end of the task that held it back;
- every instance whose deadline has passed has ended, and no overrun occurred: a hook
  counts the overruns and lets the kernel go on.

All of this holds to the end of the run, which the simulators' "N cycles" line gives, so
that a kernel that stops early does not pass (#11). A stop is seen once another instance
should have started, or a deadline has passed: the checker does not bound how long a task
runs. Three parts are not checked:

- what follows a full trace of 4,096 events;
- the end of the run, some 267 ticks on `tb-edf` and 100 on the SoC: the checker takes
  off 40,000 cycles for those before `mcycle` starts, some 25,000 on the SoC, where the
  image clears its memory first, almost none on `tb-edf`;
- the end of a run on the board, where `tools/fpga_run.py` gives no such line: the
  checker says so in a note.

The checker reads the kernel's settings (`CheckConfig`: the early release, the tie
rule, the cycles per tick) from the image.

**The variants.** `sw/edf/Makefile` builds `CheckEDF.c` several ways:

| Image | Built with | Checks |
|---|---|---|
| `CheckEDF` | | the task set above |
| `CheckEDFW` | windows | the same with register windows |
| `CheckEDFWL` | windows, `EDF_LEAD=1` | the same, released a tick early |
| `CheckTies` | `CHECK_TIES` | two tasks whose deadlines become equal while one runs: it must be preempted |
| `CheckTiesStrict` | `CHECK_TIES`, `EDF_TIES_STRICT` | the same: it must not be |
| `CheckTBS` | `CHECK_TBS` | two event-driven tasks released more often than their workloads allow, so that the server's last deadline runs ahead of the time and releases wait, are kept or are lost |
| `CheckTBSWL` | `CHECK_TBS`, windows, `EDF_LEAD=1` | the same with windows and early release, which an event-driven task must not wait for |
| `CheckDM` | `CHECK_DM`, `EDF_DM` | another set under deadline-monotonic priorities: tasks preempted by others of later absolute deadline, two of the same relative deadline that meet in both orders, two event-driven ones without a server, both released before the start |
| `CheckDML` | `CHECK_DM`, `EDF_DM`, `EDF_LEAD=1` | the same with early release |
| `CheckDMW` | `CHECK_DM`, `EDF_DM`, windows | the same with windows |
| `CheckDMWL` | `CHECK_DM`, `EDF_DM`, windows, `EDF_LEAD=1` | the same with both |
| `CheckMK` | `CHECK_MK`, `EDF_MK` | (m,k)-firm tasks: optional instances admitted, and dropped |
| `CheckMKW` | `CHECK_MK`, `EDF_MK`, windows | the same with windows |
| `CheckMKDMW` | `CHECK_MK`, `EDF_MK`, `EDF_DM`, windows | the same under deadline-monotonic priorities |
| `CheckMKQuiet` | `CHECK_MK`, `CHECK_QUIET`, `EDF_MK`, `EDF_DM`, windows, `EDF_TIME0` | the same from time 2^31, the event-driven task never released: the test must still count it |
| `CheckMKFull` | `CHECK_MK`, `CHECK_FULL`, `EDF_MK`, a tick of 80 cycles | seven optional instances that wait together, and mandatory ones that come during their tests |
| `CheckMKLater` | `CHECK_MK`, `CHECK_LATER`, `EDF_MK`, `EDF_DM` | an event-driven task of a later deadline than the optional instance, and a mandatory one of a later still |
| `CheckMKOrder` | `CHECK_MK`, `CHECK_ORDER`, `EDF_MK`, `EDF_DM` | two optional instances that wait behind a mandatory one, the shorter relative deadline being the later absolute one |

In `CheckEDF` a task releases the event-driven task twice as it ends: the second
release finds it active and is kept, and is all that releases its next instance.

`CheckDM` and `CheckDML` on `tb-edf` on 2026-12-31, built from the commit
that adds them and run by the command at the top of `CheckEDF.c`: 885 starts each, the
longest 51 and 54 cycles after due, and no register changed. The set tells the two rules
apart: with bit 10 of `CheckConfig` cleared in the dump of `CheckDM`, `check_edf.py` holds
it to EDF and refuses it.

`CheckDMW` and `CheckDMWL` on `tb-edfw` on 2026-12-31, by the same command, the bench
built with `ESCAPEMENT_DM` from the RTL of 6cfb149: 885 starts each, the longest 54 and
57 cycles after due. `CheckDMW` on `soc_sim`, built likewise, the same day, as
`tools/sim_check.sh soc` runs it, 3 million cycles: 206 starts, the longest 52.
Both pass on the board too ([results.md](results.md#the-deadline-monotonic-priorities)).

The images whose names begin with `CheckMK` run on `tb-edfw`, with `--dump CheckFirm 24`,
`--dump LeastCycles 8` and `--symbol CheckShare` besides. `tools/sim_check.sh` runs them,
and `CheckMKW` on the simulated SoC too. `check_edf.py` checks each optional instance
that starts by a sum of its own, and that one with room to spare starts when the processor stays idle. A mandatory
instance comes during a test if it starts while an optional one waits, the processor idle
before it, and the optional one starts later. `CheckMKFull` is refused without any. Until
2027-01-02 the checker told it from the dates alone: a handler that dropped the instance
whose test was preempted passed. So did one that dropped the instances left waiting behind
the one it admitted, and one that tested the first slot rather than the earliest deadline.
`CheckMKOrder` refuses one that goes by the absolute deadline under `EDF_DM`, which the
other images let pass.

On 2027-01-02, built from the commit that adds them, on a bench of its own then, named
`tb-edfmk`, the core of `tb-edfw` now:

| Image | Cycles | Mandatory | Admitted | Not run | Come during a test | Longest start after due |
|---|---:|---:|---:|---:|---:|---:|
| `CheckMK` | 4 million | 72 | 29 | 16 | 0 | 80 |
| `CheckMKW` | 15 million | 260 | 119 | 51 | 0 | 59 |
| `CheckMKDMW` | 8 million | 141 | 61 | 29 | 0 | 58 |
| `CheckMKQuiet` | 3 million | 54 | 21 | 12 | 0 | 51 |
| `CheckMKFull` | 1 million | 72 | 48 | 7 | 24 | 77 |
| `CheckMKLater` | 1.5 million | 51 | 4 | 8 | 0 | 49 |
| `CheckMKOrder` | 1.5 million | 107 | 50 | 6 | 0 | 51 |

Nine faults put by hand in the handler were each refused: every instance admitted, or
none; the other tasks' work, the accumulator or the event-driven tasks' share left out,
the last under both rules; the test run with interrupts off, or at the priority of a task;
and `EDFOPT` not told of the handler's entry and exit. That last one then passed the
image's first count of the cycles, where a count of 0 read as none yet, until 2027-01-01.
A first version divided with
interrupts off at the end of the test: without windows, a mandatory task started 135
cycles after due, past the 120 allowed, which only a run of 4 million cycles showed. Over
Escapement's kernel 150 are allowed since 2027-01-02, as an instance that comes while a
test ends waits for it: 131 at most in the traces of the ULX3S; and 200 for one overtaken
while it was being started, 175 measured. Some 16,500 starts at
random phases there, on each of eight builds, put the latest first instruction 113 cycles
after the arrival on this kernel, 123 on Escapement's (a program not kept).

The first version also read an event-driven task's last deadline under
deadline-monotonic priorities. Once 2^31 ticks old, 36 minutes at 1 µs a tick, it passed
for one to come, and the task was not counted. No image ran that long; a review found it.
`CheckMKQuiet` starts there, and refused that version.

Reviews found two more faults in it, which the images did not show. Under
deadline-monotonic priorities, the test left out the event-driven tasks of a later deadline
([mk-firm.md](mk-firm.md#in-the-kernel)): `CheckMKLater` then ends a mandatory instance
late 4 times. And it chose among the waiting slots with interrupts off: in `CheckMKFull` a
mandatory instance started 104 cycles after due, and 52 once corrected, with the deadlines
the image had then.

`CheckMargin` (`tools/check_margin.py`) sweeps the execution a task declares, with a tick
of 10 cycles, under another that preempts it. The first margin was two ticks whatever the
tick: there, 2 of the 44 instances admitted ended past their deadline (`tb-edfmk`,
2027-01-02). With the margin in cycles, 30 are admitted and none is late. With the
preempting task's execution declared without the kernel's way in and out, 6 of 48 are
late: `kernel.h` asks for it. The images at 150 cycles a tick are the same with both.

Three figures of the kernel come from programs not kept, on `tb-edfmk` on 2027-01-01. The
way in and out, 61 cycles, 22 with windows: `mcycle` over a task preempted once, less
`EDFRUN` of both tasks. The 105 cycles of `ADMIT_CYCLES`: from the test's last read of the
time to the task's first instruction.

`make -C sw/edf firm-checks` builds them over Escapement's own kernel, its `FIRM=1`. On
`tb-edfmk`, the core of `tb-edfw` now, on 2027-01-02, with the images that Escapement
c75fe12e gives, no missed deadline. No job of the CI builds them: they are run by hand,
with the options of the others and `--symbol LateReleases`:

| Image | Cycles | Mandatory | Admitted | Not run | Come during a test | Longest start after due |
|---|---:|---:|---:|---:|---:|---:|
| `CheckMK` | 4 million | 72 | 30 | 15 | 0 | 262 |
| `CheckMKW` | 4 million | 72 | 30 | 15 | 0 | 263 |
| `CheckMKDM` | 4 million | 72 | 29 | 16 | 0 | 140 |
| `CheckMKDMW` | 4 million | 72 | 29 | 16 | 0 | 144 |
| `CheckMKFull` | 1 million | 40 | 24 | 4 | 18 | 133 |
| `CheckMKDMLater` | 1.5 million | 51 | 4 | 8 | 0 | 263 |
| `CheckMKDMOrder` | 1.5 million | 107 | 48 | 6 | 0 | 142 |

The longest starts follow the end of an event-driven task, which that kernel queues on
its event first, or of a periodic one, whose instance it counts. These seven pass on the
board too, and so do the test kernel's seven ([results.md](results.md#the-mk-firm-slots)).

**Results** on 2026-12-14, on the code as committed, ties preempting except in
`CheckTiesStrict`:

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
end of the instance, waited for the last deadline. The `CheckTBS` runs fill the
trace, 4,096 events over 58,000 ticks: 2 releases went at once, 214 waited for the
previous deadline, 213 were kept and 602 were lost behind one kept.

`CheckEDFW` also passes on the simulated SoC, and `CheckEDFW`, `CheckEDFWL` and
`CheckTBSWL` on the board.

## Overruns

`sw/edf/CheckOverrun.c` makes a task overrun on purpose: its second instance runs for
two and a half periods. `tools/check_overrun.py` checks that:

- each of the two arrivals it spans counts an overrun and calls the hook with the
  task's argument;
- the next instance arrives one period after the last skipped release;
- the long instance keeps its arrival, and so its deadline.

`CheckOverrunStop`, whose hook returns `OS_OVERRUN_STOP`, must stop at the first
overrun.

`CheckOverrun` passed on `tb-edf` and, with windows (`CheckOverrunW`), on `tb-edfw`
and on the board; `CheckOverrunStop` stopped at the first overrun, as it must.

## Budgets

`sw/edf/CheckBudget.c` checks the budgets, with `tools/check_budget.py`:

- **Task 0** runs the same loop at each instance and is preempted 6 or 7 times. Its
  count must stay the same within 8 cycles, and 4 more for each preemption more.
- **Task 1**, which nothing preempts, must count its own cycles from its first
  instruction to its last, plus the handler's few. With `EDF_LEAD` that leaves out
  the wait for the arrival.
- **Tasks 2 and 3** run past their budgets. The hook must be called once for each
  such instance, its count past the budget by 1 to 11 cycles, and task 2's budget
  changed during an instance must apply from the next.
- `OSGetMaxCycles` must give the longest instance.

`CheckBudget` passed on `tb-edf`, `CheckBudgetW` on `tb-edfw` and on `soc_sim` (then
at 125 cycles a tick), and `CheckBudgetWL` on `tb-edfw` (2026-12-14); `CheckBudgetW`
passed on the board. On the bench, task 0 counted 45,040 to 45,052 cycles over its
four instances, and task 1 its own cycles plus 0 to 5. The hook read 3 or 4 cycles
past the 1,500, 15,000 and 3,000 of the budgets.

## The registers across preemptions

In the `Check` images the idle loop loads 25 registers with known values (the 16
caller-saved ones, `s0` and `s4` to `s11`) and checks them for ever. If a handler or a
task returns with one of them changed, the loop records which one in `RegisterFault`
and stops. The checker requires that the loop ran and found none changed.

The loop cannot see `gp` and `tp`, which no handler writes, nor the registers of
preempted tasks.

## U-mode

Three images, read by `tools/check_umode.py` ([umode.md](umode.md)):

- **`sw/edf/UmodeCheck.S`, the core's side**, on `tb-edfw` and the SoC. Twelve checks:
  an `mret` with KEEP enters U-mode in the handler's window, and the `ecall` back
  stays there; an `mret` without KEEP moves a window down; KEEP reads back, and a
  trap's entry clears it; sixteen nested traps wrap the windows and set the overflow
  bit, which a write of 0 clears; an `mret` with KEEP leaves `meicontext` as it was,
  and one without pops its levels.
- **`sw/edf/CheckUser.c`, the kernel's side**, on `tb-edfw`. Four U-mode tasks and
  one M-mode task over U-mode code: a U-mode task over another, with `sp` checked; 27
  faults, each ending its task; 14 instances cut at their budget while masked; the
  mask held and let go; the end call at depth 0, a fault, restarting the code under
  the tasks.
- **`sw/edf/UpmpCheck.S`, the PMP on the SoC**, on `soc_sim` and the board. U-mode
  runs a list of accesses, and the traps must come in order with the expected causes:
  14 traps, among them a custom CSR, `mret`, `wfi`, `h3.block` and `h3.unblock` from
  U-mode, a store to the low half of the SRAM, a jump into the high half, and a load
  and a store where no peripheral answers. The word written to the high half must
  read back.

`sw/edf/PmpCheck.c` checks the PMP's refusals in machine mode, as Escapement's stack
guard makes them: a load and a store in a guarded block must trap, alone and behind a
store to the bus.

`tools/check_forth.py --faults` checks the Forth in U-mode on the simulated SoC: a
fault at the console, a fault in a slot, and a slot's word stuck, each stopped while
the console goes on.

## The unit under a debugger's halt

The bench of `sim/rp2350` has no debug module, so `sim/unit/tb_edf_halt.v` drives the
unit's `halted` input itself, under Icarus Verilog:

- halted at each phase of a tick of 5 cycles, `EDFTIME` and `EDFPHASE` hold, and at
  the end the time is that of the cycles not halted, to the cycle;
- a periodic slot whose arrival is 10 ticks away is not released while halted, and is
  released when the time reaches its arrival;
- claimed at trap level 1, its cycles (`EDFRUN`) count, but not while halted.

`make -C fpga test` runs it with the SoC's block benches. The board checks the same
with a real debugger (`fpga/BOARD-CHECKS.md`, step 8).

## Escapement's model of the unit

A kernel built for Xh3edf leaves its scheduling to the unit, so Escapement tests such a
kernel on the host on a model of the unit in C (Escapement's `test/host/xh3edf_model.c`,
issue escapement#207). The model's scripts, `test/host/xh3edf/*.txt` there, are CSR
accesses and the value each read must give. `tools/xh3edf_replay.sh DIR` replays them on
`hazard3_edf.v` under Icarus Verilog (`sim/unit/tb_edf_script.v`, its steps written by
`tools/xh3edf_steps.py`): the unit is left 600 cycles after each write, each read and
each tick, its `halted` input holding the time, and a read of `EDFNEXT` claims, as the
core's does. The scripts are replayed on the unit built without its deadline-monotonic
priorities (`EDF_DM`), then with them; one whose name begins by `dm` asks for them, and
runs on the second alone.

On 2026-12-18 the eight scripts of Escapement's branch `xh3edf-host-model` (f742e2f)
passed, 341 steps, and passed again with 16 cycles to settle; the eight take some 12
seconds. Of the 20 faults `tools/edf_mutants.sh` then put in `hazard3_edf.v`, 17 of
which it ran on the bench of `sim/rp2350`, some 10 minutes each, the scripts caught 12.
They missed the budgets' 7, which the model leaves out, and `evstart`, an event-driven
task's `EDFSTART` taken as its deadline less its relative one: the two differ when the
task is released while the server's last deadline is still to come, and no script reads
`EDFSTART` then. The ten scripts of the Escapement that `sw/deps.mk` pinned from
2026-12-22 passed, 363 steps. Eleven since 2027-01-02, with `dm.txt`, they passed that
day, 430 steps, and `tools/sim_check.sh` replays them. Both builds took some 30 seconds on
an M1 on 2026-12-31.

## Mutants

`tools/edf_mutants.sh` injects one fault at a time into a copy of the unit and the
windows, builds the bench from it, runs the image named, and fails unless the check
catches the fault. Each mutant is a `sed` expression on one file; a mutant whose
expression changes nothing is an error, so that none passes for want of applying.
The whole run of 2026-12-16 caught 28 of 28: 26 at once, and `tie` and `strict` once
their expressions followed a rename (`absdl[top]` to `top_dl`) that had left them
unapplied (47378ac).

**The scheduler and the windows.** All thirteen were caught (2026-12-13; `tie` and
`strict` again on 2026-12-14, on the images of the tie rule swapped):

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

`latest`'s margin depends on where the code falls: its worst start came 185 cycles
after due, for a limit of 120, but 122 with the code of the commit before. The checks
themselves never come above 58 cycles.

**The budgets.** The six were caught too, on 2026-12-14:

| Mutant | Fault | Image | Caught by |
|---|---|---|---|
| `nolevel` | a cycle counts whatever the level of traps | `CheckBudget` | task 0 counted 45,317 to 45,434 cycles |
| `nostarted` | the wait of an early release counts | `CheckBudgetWL` | task 1 counted 136 to 140 cycles more than its own |
| `nospent` | the bit set again at each cycle past the budget | `CheckBudget` | the hook called without end, no instance done |
| `budget0` | a budget of 0 sets the bit | `CheckBudget` | the hook called for tasks 1 and 0, 99 times |
| `nobmtip` | a budget's bit does not raise the timer interrupt | `CheckBudget` | no call of the hook |
| `norestore` | `EDFDONE` does not give back the preempted task's count | `CheckBudget` | task 0 counted 1,859 to 7,009 cycles |

**U-mode.** Six mutants break KEEP, the `ecall`, the overflow bit, Xh3irq's pop and
the opening of the time, one at a time; all six were caught in the whole run of
2026-12-16:

| Mutant | Fault | Image |
|---|---|---|
| `nokeep_pop` | an `mret` with KEEP pops the window and the level all the same | `UmodeCheck` |
| `ecall_push` | an `ecall` from U-mode pushes | `UmodeCheck` |
| `keep_sticky` | KEEP is not cleared when a trap is entered or left | `UmodeCheck` |
| `no_ovf` | the overflow bit is never set | `UmodeCheck` |
| `irq_pop` | an `mret` with KEEP pops Xh3irq's context | `UmodeCheck` |
| `no_utime` | `EDFCTRL` bit 2 does not open the time to U-mode | `CheckUser` |

**The halt.** Three mutants take `halted` out of the tick (`halt_tick`), of the cycles
toward it (`halt_prescale`) and of the budget's count (`halt_charge`).
`sim/unit/tb_edf_halt.v` catches each (2026-12-16).

**The clear.** Three mutants keep a slot's waiting release that comes in the cycle of
the write (`clear_wait`), its `pending` (`clear_pending`) and its `signal`
(`clear_signal`). `sim/unit/tb_edf_clear.v` catches each (2026-12-20). The CI's whole run
of 2026-12-24, on cc3d384 (merged as 8c20cae, the same `hazard3/`), caught 31 of 31.

**Deadline-monotonic priorities.** Ten mutants, which `sim/unit/tb_edf_dm.v` catches
(2026-12-31):

| Mutant | Fault |
|---|---|
| `dm_arrival`, `dm_event` | a periodic, or an event-driven, release keeps the absolute deadline as its order |
| `dm_select`, `dm_done` | the selection, or the task given back by `EDFDONE`, compared by the absolute deadline |
| `dm_lower`, `dm_higher` | among equals the lower slot does not preempt, or the higher one does too |
| `dm_top` | the slot of the task given back by `EDFDONE` is not followed |
| `dm_ties` | `EDFCTRL` bit 1 decides among equals |
| `dm_server` | the server gives the event-driven deadlines |
| `dm_off` | bit 3 can be set without `EDF_DM` |

The bench's first version let `dm_server` pass: it wrote `EDFTIME` between its two
releases, which sets the server's last deadline too.

**(m,k)-firm slots.** Twenty-one mutants, which `sim/unit/tb_edf_mk.v` catches
(2027-01-01):

| Mutant | Fault |
|---|---|
| `mk_pattern`, `mk_mod`, `mk_overrun` | the accumulator compared strictly, set to 0 at a mandatory arrival, or not moved by an overrun |
| `mk_ready`, `mk_active`, `mk_replaced` | an arrival does not undo an admission of its cycle, or a mandatory one leaves the slot waiting |
| `mk_trial`, `mk_trial_next` | an arrival does not end the trial, or not one opened in its cycle |
| `mk_untried`, `mk_slot`, `mk_over_ready` | an admission without a trial, by another slot's, or while a slot is ready |
| `mk_line_ready`, `mk_line_depth` | the line raised over a slot ready, or over a task |
| `mk_delete`, `mk_cfg_trial` | `EDFCFG` leaves the slot waiting, or its trial open |
| `mk_server` | `EDFSRV` reads the time |
| `mk_range` | `EDFOPT` takes a slot past the last |
| `mk_raw` | `EDFOPT` takes what `csrrs` merges, not its operand |
| `mk_enter`, `mk_leave` | `EDFOPT`'s bit 6 or 7 without effect |
| `mk_off` | the slots there without `EDF_MK` |

`mk_trial_next` was the unit's first version: the bench found it. The bench's own first
version let `mk_slot` pass, having only one slot waiting.

**One fault is left out** of the script because it changes nothing: forwarding a
result to an instruction of another window. A bubble always separates the last
instruction of one window from the first of the next, and the run with that check
removed for rs1 gave a trace identical to the real core's, cycle for cycle (header of
`tools/edf_mutants.sh`). The tests stay in the core, as a guard that costs two
comparators.

## What the checks missed at first

- **`latest`** (the selection picks the latest deadline) passed the first version of
  the checker. The wrong task started first, but each earlier deadline preempted it
  within a few cycles, so the order of events looked like EDF; only the lost time
  gave it away. The checker allowed two ticks then. It now allows 120 cycles.
- **`tie`** passed because `CheckEDF` never produces equal deadlines. `CheckTies` was
  added to cover that; with ties preempting by default, the strict variant
  `CheckTiesStrict` now catches it.
- **Same-tick arrivals.** A review found that the checker ignored instances arriving
  on the same tick as a start: a later deadline could start first and be preempted
  within the tick unseen. The checker now places each tick's start to the cycle. A
  synthetic trace of that fault now fails, whether the correction comes 45 cycles late
  (wrong order) or 135 (too late).
- **A kernel that stops.** The checker replayed the log up to its last event, and
  `CheckEDF.c` set no overrun hook, without which a kernel stops at its first overrun:
  a log cut short passed, whatever was due after it (#11, found by a review on
  2026-12-24).
- **Bugs in the unit and the kernel.** The same review, and a second one, found
  these, all fixed before the runs above:
  - an overrun lost when software cleared `EDFOVR` in the same cycle;
  - an early release counting an instance as an overrun when it was on time;
  - the early-release wait blocking tasks with earlier deadlines;
  - a debugger's read of `EDFNEXT` claiming a slot;
  - task levels able to use up the register windows;
  - slot numbers of `EDF_SLOTS` or more aliasing real slots;
  - `OSCreateTask` doing nothing after the start;
  - an overrun not counted when the deadline equals the period.
- **A halt's effect on the time** was seen only on the board
  ([results.md](results.md#what-the-board-found)), the simulations having no debugger.
  `tb_edf_halt.v` and its three mutants now cover it.

## The SoC

**The shared blocks.** The blocks the two cores share have benches of their own in
`fpga/test/`, under Icarus Verilog. `make -C fpga test` runs them; each prints `ok`, or
its first differences and exits 1.

| Bench | Checks |
|---|---|
| `tb_sram` | random traffic from both cores against a model, each read checked |
| `tb_sio` | the same for SIO |
| `tb_arbiter` | the same for the arbiter, with a slave that waits, and the cores reset while it ends a read: the transfers both start next must each go out; its ERROR responses reach the core whose data phase it is, and it alone |
| `tb_monitor` | the cores increment shared counters with `lr.w` and `sc.w`; each counter must end equal to the `sc.w` that held on it. Core 1 reaches the counters through the SRAM's mirror, 64 KiB above: a write there must clear a reservation of the address below |
| `tb_live1` | core 1 reset while its write waits in the SRAM or the arbiter: the write must not land |
| `tb_uart` | the UART looped on itself: its bit time, FIFOs and interrupts; TXFF at 32 bytes, and the 33rd lost |
| `tb_link` | which of the USB's and the ESP32's lines the console listens to, for each state of both |
| `tb_ticks` | `soc_ticks` at five clocks: 1,000 of its microseconds must take exactly `SOC_KHZ` cycles |
| `tb_io` | IO_BANK0's levels and edges, their enables and the interrupt line, against the pins driven |
| `tb_pwm` | the slices' periods, shares and wraps, alone and running together |
| `tb_spi` | SPI0 looped on a model of a device, in the four modes and several frame sizes and rates |
| `tb_qmi` | the QMI against a model of the IS25LP128: its ID, reads through the XIP, erase and program through the direct mode, the ERROR of the XIP meanwhile, a full DIRECT_TX, the pulses after reset, and CS raised after the XIP's read though the other core set ASSERT_CS0N |
| `tb_sdram` | the controller and its cache against a model of the SDRAM that checks its timings: bytes, halfwords and words at random over the 32 MiB, hits, misses, evictions, a word read the cycle after it is written, the refreshes |

The blocks of the pins, the flash and the SDRAM were checked by mutants, each a fault
put in by hand that its bench must catch (2026-12-17): 16 of 17 for the pins; for the
SDRAM's cache 7 of 8, the eighth equivalent (a tag written early, while no lookup can
read it), and 5 of 5 on the SDRAM's timings; for the QMI 12 of 13, the thirteenth
equivalent (no gap cycle after the XIP's read: CS still rises for a cycle, 53 ns,
where the flash asks 7).

On 2026-12-31, 33 faults put in by hand, under Icarus from the OSS CAD Suite of
2026-12-12, are each caught; 29 were not by the benches of `80153c4`:

- `hready_resp` held low and `hresp` held high in the pins, the PWM, SPI, the UART and
  the QMI's registers, which must never wait nor answer an ERROR; the same in the SDRAM;
- in the arbiter, each core's `hresp` held low, held high, or core 0's given on core
  1's data phase, and core 1's `hready_resp` held low;
- in the PWM, slice 1's or 2's outputs stuck or crossed, slice 1 at half its rate, not
  started by EN, or taking slice 2's CC, a wrap of either not seen, and an output always
  high or always low that changes for a cycle a period;
- in the UART, TXFF never set, set a byte early, and the byte too many written over the
  first, or counted.

**The SoC whole**, on `soc_sim`:

| Check | What it runs |
|---|---|
| `tools/check_forth.py` | a session at Escapement Forth's console; with `--i2c`, `--accel`, `--display`, its I2C examples typed unchanged; with `--faults`, the faults of U-mode; with `--trace`, the events of the web page's timeline; with `--linked`, the pins sent to a page over Bluetooth; with `--events`, words run on an event, on a build of its own |
| `tools/check_uart.py` | Escapement's two UART examples, on its own port |
| `tools/check_gpio.py` | the GPIO an image of Escapement's port drove |
| `tools/check_litmus.py` | Escapement's memory-model litmus tests on the two cores |
| `tools/check_soak.py` | the endurance test and the watchdog's two resets |

Escapement's port has its own criteria, those of its `tools/pico2_check.py`, which
`IPCPico2`, `SoakPico2`, `FIFOCoresPico2`, `FourSlotCoresPico2` and
`ThreeSlotCoresPico2` passed on the simulated SoC
([results.md](results.md#escapements-port-on-the-simulated-soc)).

**What the SoC's checks found:**

- `FIFOCoresPico2` found the SoC's one fault of the two cores' memory. Its first runs
  lost a record of each core, and with `--tick-cycles 150` took 502 of one core's 500:
  the SoC had no global exclusive monitor, every `sc.w` held, and both cores'
  operations on one queue went through. With `soc_monitor.v` they pass.
- The first simulation at 18.75 MHz found that TIMER0 counted 18 cycles to the
  microsecond, not 18.75: the sum of `soc_ticks.v`'s thousandths overflowed 10 bits,
  which 12.5 MHz never reaches. `tb_ticks` now covers five clocks.
- A review of the code (2026-12-17) found two faults no bench reached: a core's
  transfer lost when both cores start one as a slave ends a data phase begun before
  their reset, and CS left low after the XIP's read when the other core had set
  ASSERT_CS0N meanwhile, so that the flash took the next command for more of the
  read. Both are fixed, and `tb_arbiter` and `tb_qmi` now fail without the fixes.
  It also found that the boot ROM ran the SRAM as it was when the flash stayed busy,
  and that the image's sum left out its entry point. The ROM now stops in both cases;
  `soc_sim` booted an image with its entry moved by 4 bytes, and one with a bit of a
  word changed, and neither ran; on the board, `MemCheck` booted from the flash and
  ended with no error, and with its entry moved core 0 stayed in the ROM's `fail`
  (2026-12-17). `soc_sim --flash-busy` keeps the flash busy: busy for 300,000 cycles,
  the ROM waited, then booted `LatencyEDFW` from the flash (23.0 cycles); busy for
  ever, `LatencyEDFW` loaded into the SRAM did not run in 80 million cycles, where the
  ROM's 2^20 reads of the status take 53.5 million, 51 cycles each, and the old ROM
  would have started it.
- The board found that the SDRAM's controller took each beat of a read a cycle late:
  every word's second halfword read twice. The two SDRAM models, `test/sdr_sdram.v` and
  `soc_sim`'s, had made the controller's mistake and passed it. Both were fixed with
  it, and a mutant of the old capture now fails `tb_sdram` (2026-12-17).
- `UpmpCheck` found that the PMP reads R from bit 2 of a region's configuration and X
  from bit 0: the RP2350's erratum E6, which the core keeps ([umode.md](umode.md)).

**Proofs.** Two of the changes that raised the frequency were checked formally with
yosys: the CSR unit's registers and outputs are proved the same before and after the
unit merges its own writes, and a bounded proof finds the registered copy of the top
deadline equal to the original for 16 cycles from reset. A later equivalence check of
the CSR unit did not conclude in five hours and was stopped; for that change the
evidence is that every image of the benches gives the same cycles as before
([results.md](results.md#the-soc)).

## The board

[fpga/BOARD-CHECKS.md](../fpga/BOARD-CHECKS.md) is the procedure, eleven steps from the
bitstream to the flash and the SDRAM. It adds what only hardware can check: the
debugger's halt and reset against the watchdog, a single step across a KEEP `mret`, the
time stopped under a halt, the pins. On 2026-12-16 every step passed at 12.5 MHz and at
18.75 MHz, except step 7, the I2C, not run ([results.md](results.md#on-the-board)). On
2026-12-25 they passed again at 18.75 MHz, with Escapement's kernel on Xh3edf besides,
but the I2C and what needs a hand on the board, not run again.

## Not verified

- **The endurance of Escapement's kernel on Xh3edf, beyond an hour.** On the board,
  `LiveTasksPico2` has run an hour with the windows and `TaskWrapPico2` nearly three
  hours. `SoakPico2` cannot be judged on this target (docs/results.md, 2026-12-25), and
  `SoakEDF` runs on the test kernel.
- **The counts saturating.** 24 bits are not reached in `CheckBudget`; no run checks
  the saturation.
- **I2C on hardware, beyond one hub.** On the board, I2C0 has served a Grove hub's
  SHT4x, ADXL345 and display (docs/results.md, 2026-12-17); I2C1 has run in
  simulation only, against the models.
- **The pins' timing on hardware.** No logic analyser has been put on `TaskLEDPico2`
  and `TestTimerEventPico2`.
- **The kernel clock's wrap in simulation, and under the port's soft kernel**
  (`TaskWrapPico2`), some 18 minutes of simulated time. On the board, the port's hard
  kernel and Escapement's kernel on Xh3edf have passed it (docs/results.md, 2026-12-25).
- **The watchdog against U-mode.** PMP region 3 lets a Forth word reach the watchdog,
  so a soak of the U-mode Forth does not by itself show that the watchdog cannot be
  stopped.
- **Hazard3's own tests.** The changes to the core have been checked by the images
  and benches above. Hazard3's test suite and its riscv-formal setup, under
  `hazard3/test/`, are as imported: nothing in this repository runs them on the
  changed core, and they model a single register file.
