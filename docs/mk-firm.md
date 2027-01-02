# (m,k)-firm tasks on Xh3edf: a design

**A design, of 2026-12-31, whose three steps are built: the unit's part, behind the
parameter `EDF_MK`, the admission handler of the test kernel, `sw/edf` built with
`EDF_MK`, and Escapement's kernel, built with `FIRM=1`. The SoC has the unit's part, and
the board ran both kernels on 2027-01-02 ([results.md](results.md#the-mk-firm-slots)).**
It is the second item of step 11 of [ROADMAP.md](../ROADMAP.md), Escapement's soft kernel on the
unit. [ideas.md](ideas.md) holds the first sketch, which this page replaces where they
differ. [xh3edf.md](xh3edf.md) describes the unit as it is.

## What the soft kernel does

Of any *k* consecutive instances of a periodic task, *m* are mandatory and the others
optional. Escapement's `EscapementSoft.c` is the reference:

- the first instance is mandatory, and the pattern spreads the others evenly;
- an optional instance waits until no mandatory or event-driven instance is ready or
  under way;
- it is then tested once. Admitted, it takes its normal priority and runs. Refused, it is
  dropped;
- one never started is replaced by the next instance, and that is no overrun.

The test (`IsTaskSchedulable`) adds the instance's execution time, the mandatory work
released before its deadline, and the share of the event-driven tasks. It loops over
every task, so it stays in software.

## Why an optional instance is not claimed before its test

The first sketch let a read of `EDFNEXT` claim the optional instance, then ran the test
in its handler. Read against `hazard3_edf.v`, it fails in five ways:

1. **A stale key.** An optional instance replaced while ready changes its key. `best_key`
   is a cycle late, so a claim in the next cycle gives `top_key` the old deadline.
2. **A double service.** A release overrides a claim of the same cycle. The slot would be
   on the stack and ready at once.
3. **A false overrun.** An arrival during the test finds the slot active: it is skipped,
   and it may be a mandatory one.
4. **The budget.** The cycles of the test are charged to the task.
5. **An inversion.** A mandatory instance of a later deadline waits for the whole test.

## The design

An optional instance stays out of the unit's selection until the kernel admits it.

### In the unit

Per slot:

- *m*, *k* and an accumulator `acc`, 8 bits each. `acc` starts at *k* − 1. An arrival is
  mandatory if `acc + m >= k`, and `acc` becomes `(acc + m) mod k`: *k* is subtracted
  from the sum when it is reached, without a division. With all three at 0, as after
  reset, every instance is mandatory: the slot is a hard task's;
- a bit `waiting`: an optional instance has arrived, and is not admitted. Such a slot is
  neither `ready` nor `active`.

At an arrival of a periodic slot that is not active:

- a mandatory instance is released as today, and clears `waiting`;
- an optional one sets `waiting`, with its absolute deadline. If it was set already, the
  instance before is replaced, without an overrun.

An arrival that finds the slot active is an overrun as today. It is skipped, but `acc`
moves: Escapement counts it in the pattern.

One interrupt line, the **admission line**, is high while a slot is waiting, none is
ready and the stack is empty. It can be registered. The comparison that decides a
preemption, on the critical path, does not see the waiting slots.

### Registers

| CSR | Access | Meaning |
|---|---|---|
| `EDFMK` (0xbd8) | RW | the slot of `EDFSEL`: *m* in 7:0, *k* in 15:8, `acc` in 23:16 |
| `EDFOPT` (0xbd9) | RW | read: the waiting slots in 15:0, and in bit 31 whether the trial stands. Write: a slot in 3:0, and in 5:4 *try* (1), *admit* (2) or *drop* (3); bit 6 as the handler starts, bit 7 as it ends ("The budgets", below) |
| `EDFSRV` (0xbda) | RO | the server's last deadline (`tbs`), which the test needs under EDF |

*try* opens a trial of a waiting slot. An arrival of that slot ends the trial, and so
does a write of the slot's `EDFCFG`, which clears `waiting` too. *admit* clears
`waiting` and makes the slot ready and active with its normal key; *drop* only clears
`waiting`. Both do nothing if the trial has ended, and both end it. In the same cycle,
the arrival wins. *admit* also does nothing while any slot is ready. Without the first
rule, an arrival just before the write would admit an instance never tested. Masking
interrupts does not prevent it: the unit's time runs on.

### In the kernel

The admission line gets the lowest priority, 0, and line *d* of the scheduler priority
*d* + 1. Any task therefore preempts the admission handler, whatever its deadline. The
handler:

1. reads `EDFOPT`, and picks the waiting slot of the earliest deadline, or of the shortest
   relative one under deadline-monotonic priorities. No second selection is built in the
   unit;
2. opens the trial, **then** reads the slot's deadline again. If it changed, the instance
   was replaced since; if another slot waits since, the choice may be another. Either way
   the handler returns, and is called again;
3. adds up the mandatory work of the other tasks, with interrupts on, and under
   deadline-monotonic priorities that of the event-driven ones. If a task that preempted it
   created another, it returns too, and starts over;
4. turns interrupts off, reads `EDFTIME`, and under EDF `EDFSRV`, for the event-driven
   tasks' share. It compares the end with the deadline, and writes *admit* or *drop*. It
   divides nothing here: a mandatory task that arrives meanwhile waits;
5. returns, whether the write took effect or not. The admitted task is started by line 0,
   as any other; if a slot still waits, the admission line is still high.

The comparison at step 4 keeps a margin, for the cycles from the read of the time to the
task's first instruction: in `sw/edf/edf.c` (`ADMIT_MARGIN`), a tick and
150 cycles rounded up to ticks, two ticks in all at 150 cycles a tick. It covers that way
once. What the kernel takes for each task that preempts the instance, some 61 cycles,
22 with register windows (2027-01-01, `tb-edfmk`), goes in that task's declared execution.
The devices' handlers are in no sum either: what they can take before an instance's
deadline goes in its own.

**Reading the slots.** `EDFSEL` is shared, so each slot is read with interrupts off, for a
few cycles, in the choice of step 1 too. `EDFARR` and `acc` change together at an arrival:
the handler reads `EDFARR`, `EDFMK`, then `EDFARR` again, and starts over if it changed.

**The mandatory work.** Of the next *n* arrivals of a slot, `floor((acc + n·m) / k)` are
mandatory, or all *n* when *k* is 0. This replaces the soft kernel's
`NextMandatoryArrivalTime`.

**No snapshot of all the slots is needed**, by this argument, which the tests of the
handler must confirm. A mandatory instance that arrives during the test preempts the
handler, and has ended when the handler goes on. If its slot was read before, it is
counted although it is done: the test is only stricter. If its slot is read after, its
cost is in the time read at step 4. The argument has two conditions:

- that second instance has run before step 4. One that arrived just before its slot was
  read may not have: a short window of interrupts would not do, as an arrival takes
  some cycles to become an interrupt. The unit refuses *admit* while a slot is ready,
  which an instance is from the cycle that moves `EDFARR`. The handler then returns, the
  mandatory instance runs, and the admission line comes back;
- under EDF, the server's deadline is read with the time, at step 4. An event-driven task
  that ran during the test has moved it. Under deadline-monotonic priorities there is no
  server: such a task is counted from step 3 on, and again by the time if it ran since.

**Under deadline-monotonic priorities, every event-driven task counts**, whatever its
deadline. The first version left out, as the soft kernel did until 2027-01-02, those that
the optional instance goes before. Put off by it, such a task then put off a mandatory one of a longer
deadline still, which missed its own: `CheckMKLater` shows it. With all of them counted,
the work released before the instance's deadline ends before it. The processor is then
idle, or begins work released since, as it would without the admission: nothing is put off
beyond. A task whose execution `OSSetExecution` does not give is left out. Under EDF the
share kept for the event-driven tasks covers them all, once it is set: in `sw/edf`, it is 0
until `OSSetAperiodicUtilization` gives it.

## What needs care

- **The budgets stop counting.** The unit charges a task while its trap level equals the
  depth of the stack. A task that preempts the admission handler is one trap deeper, and
  would never be charged. The handler writes bit 6 of `EDFOPT` as it enters, before it
  turns interrupts on, which takes it out of the trap level, and bit 7 as it leaves,
  after it turns them off, which puts it back. The handler must return by `mret`, not go
  on to the claim of `edf_a.S` as a device's does: the admitted task would run in the
  handler's own trap, with the bit still set.
- **A window and a line more.** With register windows, the handler takes one: with 16
  windows, the elaboration refuses more than 12 slots. The admission line is the
  unit's 16th, which no task of a unit of 15 slots raises. A build with 16 slots would need another.
- **The devices' handlers** keep priority 15, above both, but for a task on line 14, which
  takes a 15th slot and is now at 15 too.

## Differences from the soft kernel

- **An arrival after *admit*, before the task's first instruction.** The soft kernel
  replaces the instance without a word. Here it is an overrun. An admitted instance was
  promised to end before its deadline, so before that arrival, since the kernel refuses a
  deadline past the period. If it did not, a declared execution time is wrong, and saying
  so is better.
- **Early release.** `EDFLEAD` would replace a waiting instance before its successor
  arrives. The first version refuses it with (m,k)-firm tasks, as it is built.
- **The count of the mandatory work** is exact here. The soft kernel's rounds up: with
  (2,3), it can count two mandatory instances where one arrives. The unit's test admits
  instances that the soft kernel drops, and test 4 must allow it.
- **The event-driven tasks under deadline-monotonic priorities** count whole instances
  here, from the time of the test. The soft kernel cuts the last one at the deadline, and
  starts from the task's last deadline if it is still ahead: it can admit an instance
  that is dropped here.

`startInstance` is no difference: it only puts off the first arrival, a value of `EDFARR`.
`OSGetTaskInstance` needs a count of its own, which `acc` does not give.

## What is known, and what is not

Checked on 2026-12-31 by a script that this repository does not hold:

- the accumulator gives the pattern of `EscapementSoft.c`, for every *m* ≤ *k* ≤ 255, over
  two periods each;
- the count of mandatory arrivals is right for every *m* ≤ *k* ≤ 40, from each value of
  `acc`, up to 2*k* arrivals.

Measured on 2027-01-01: the unit's size, 446 LUT4 and 206 flip-flops more with 8 slots,
and the core's frequency, the same within the seeds' spread
([results.md](results.md#the-unit-alone-by-number-of-slots)). The SoC with it is placed at
20.36 MHz at worst on four seeds, above its 18.75.

Not known:

- the longest the test takes on this core. The shortest seen, from an idle processor to the
  first instruction of the instance admitted, is 208 cycles (`CheckMKDMW`, 2027-01-01,
  ULX3S). The soft kernel's takes at most 34 µs at 125 MHz
  on an RP2040 (Escapement's `docs/method.md`). The processor is otherwise idle then, but
  the optional instance waits.

## The tests to write first

1. **The pattern**, on the unit alone: (1,1), (1,3), (2,5), (255,255), and an overrun in
   the middle of a pattern.
2. **An arrival around each write**, on the unit alone: *try*, *admit* and *drop*, an
   arrival of the slot one cycle before, in the same cycle, and one after. A slot is never
   both waiting and active, and no untested instance is admitted.
3. **A preemption during the test**, on the bench: a mandatory instance of a later
   deadline than the optional one starts at once, its budget is charged, and the trial
   goes on. Then an event-driven one, which moves the server's deadline.
4. **The schedule**, against `EscapementSoft.c` on the same task sets, under EDF and
   deadline-monotonic priorities, with the differences above.

## Order of the work

1. The unit's pattern and `waiting`, with tests 1 and 2; its size and frequency measured.
   Done, 2027-01-01.
2. The admission handler in `sw/edf`, with test 3. Done in simulation and on the board,
   2027-01-02 ([verification.md](verification.md#the-schedule-against-edf), `CheckMKFull`),
   but for the event-driven task during the test, which no run has shown yet.
3. Escapement's soft kernel over the unit. Done in simulation and on the board, 2027-01-02,
   but for the pool, the budgets, the early release and user mode, refused with it
   ([verification.md](verification.md#the-schedule-against-edf)). Test 4 was done on the
   host alone, over Escapement's model of the unit and without event-driven tasks (its
   `test/host/README.md`).

Each step stops the work if the SoC no longer holds its 18.75 MHz.
