# Xh3edf reference

The registers, bits and rules of escapement-core's two additions to Hazard3: Xh3edf,
the scheduler unit, and the register windows with their `MWINDOWS` register. This page
says what each register does. [edf.md](edf.md) explains why the unit is built this way,
and [umode.md](umode.md) how the kernel uses `MWINDOWS` to run tasks in U-mode.
[glossary.md](glossary.md) defines the terms (slot, instance, tick, budget, window).

The sources are `hazard3/hdl/hazard3_edf.v` (the unit), `hazard3/hdl/hazard3_csr.v`
(its place among the CSRs, `MWINDOWS`) and `hazard3/hdl/hazard3_core.v` (the windows).
`hazard3/hdl/hazard3_csr_addr.vh` holds the addresses, and `sw/edf/edf.h` repeats them
for software.

- [Configuration](#configuration)
- [Register map](#register-map)
- [The time](#the-time)
- [Slot registers](#slot-registers)
- [Claiming and ending a task](#claiming-and-ending-a-task)
- [Releasing an event-driven task](#releasing-an-event-driven-task)
- [Overruns and budgets](#overruns-and-budgets)
- [Interrupts](#interrupts)
- [MWINDOWS and the register windows](#mwindows-and-the-register-windows)
- [Access from U-mode](#access-from-u-mode)
- [Under a debugger](#under-a-debugger)
- [Software sequences](#software-sequences)

## Configuration

Parameters of the core, in `hazard3/hdl/hazard3_config.vh`. The bench and the SoC set
them in `sim/rp2350/config_rp2350.vh`.

| Parameter | Meaning | Bench and SoC |
|---|---|---|
| `EXTENSION_XH3EDF` | 1 to include the unit | 1 with `ESCAPEMENT_EDF` defined |
| `EDF_SLOTS` | number of slots, 1 to 16 | 8 |
| `EDF_IRQ_BASE` | first of the unit's 16 external interrupt lines | 64 |
| `EDF_BUDGET_BITS` | width of the cycle counts, 0 for no budgets, at most 32 | 24 |
| `EDF_DM` | 1 to include the deadline-monotonic priorities of `EDFCTRL` bit 3 | 1 with `ESCAPEMENT_DM` defined |
| `EDF_MK` | 1 to include the (m,k)-firm slots, `EDF_SLOTS` being 15 at most | 0; 1 with `ESCAPEMENT_MK` defined, as in `tb-edfmk` |
| `REGFILE_WINDOWS` | number of register windows: 1 for none, else a power of two from 2 to 16 | 16 with `ESCAPEMENT_WINDOWS` defined |

The elaboration stops with an error if Xh3edf is configured:

- without Xh3irq (`EXTENSION_XH3IRQ`);
- with fewer than 16 interrupt lines from `EDF_IRQ_BASE` (`NUM_IRQS`);
- with fewer than 4 priority bits (`IRQ_PRIORITY_BITS`);
- with `EDF_SLOTS` outside 1 to 16, or `EDF_BUDGET_BITS` outside 0 to 32;
- with `EDF_MK` and 16 slots;
- with 2 or 3 register windows, which leave no level for tasks;
- with `EDF_MK` and register windows, and more slots than `REGFILE_WINDOWS - 4`.

The stack of running tasks is 16 levels deep. With register windows it is
`REGFILE_WINDOWS - 3` levels, 13 with 16 windows: three windows are kept for the code
under the tasks, the overrun handler and an exception. With `EDF_MK`, the handler of the
admission line takes one more, which the limit on the slots keeps.

## Register map

All are custom machine-mode read-write CSRs. A read or write from U-mode is an illegal
instruction, except the three reads `EDFCTRL` bit 2 opens
([Access from U-mode](#access-from-u-mode)).

| CSR | Address | Access | Meaning |
|---|---|---|---|
| `EDFCTRL` | 0xbc0 | RW | enable, tie rule, U-mode reads, order of the slots, cycles per tick |
| `EDFTIME` | 0xbc1 | RW | the time, in ticks |
| `EDFSEL` | 0xbc2 | RW | the slot the slot registers address |
| `EDFARR` | 0xbc3 | RW | the slot's next arrival |
| `EDFPER` | 0xbc4 | RW | the slot's period; 0 for an event-driven task |
| `EDFDL` | 0xbc5 | RW | the slot's relative deadline |
| `EDFABS` | 0xbc6 | RO | the slot's absolute deadline |
| `EDFCFG` | 0xbc7 | RW | the slot's flags |
| `EDFOVR` | 0xbc8 | W1C | overruns in 15:0, budgets spent in 31:16 |
| `EDFNEXT` | 0xbc9 | RO | read: claim the slot that preempts |
| `EDFDONE` | 0xbca | RW | write: end the task on top; read: the stack |
| `EDFREL` | 0xbcb | RW | write: release an event-driven slot; read: the time |
| `MWINDOWS` | 0xbcc | RW | the register windows' control |
| `EDFLEAD` | 0xbcd | RW | how many ticks early periodic slots are released |
| `EDFPHASE` | 0xbce | RO | cycles since the last tick |
| `EDFSTART` | 0xbcf | RO | the arrival, or release, of the task on top |
| `EDFBUD` | 0xbd4 | RW | the slot's budget, in cycles |
| `EDFUSED` | 0xbd5 | RO | the slot's cycles in its instance under way, or its last |
| `EDFMAX` | 0xbd6 | RW | the most cycles of the slot's instances that ended |
| `EDFRUN` | 0xbd7 | RO | the cycles so far of the task on top |
| `EDFMK` | 0xbd8 | RW | the slot's *m*, *k* and accumulator |
| `EDFOPT` | 0xbd9 | RW | read: the optional instances waiting; write: try, admit or drop one |
| `EDFSRV` | 0xbda | RO | the server's last deadline |

The range 0xbc0 to 0xbcf is full, so the four budget registers come after Hazard3's
`PMPCFGM0` at 0xbd0 and the reserved 0xbd1. They exist only when `EDF_BUDGET_BITS` is
above 0; without budgets, an access to them is an illegal instruction. So are the last
three without `EDF_MK`.

A write to a read-only register is ignored. All registers reset to 0, so the unit
leaves reset disabled, with no slot periodic.

## The time

### EDFCTRL (0xbc0)

| Bits | Name | Meaning |
|---|---|---|
| 0 | enable | The time base runs. |
| 1 | ties | A ready slot whose deadline *equals* the running task's preempts it, as in Escapement. Clear, only a strictly earlier deadline preempts. |
| 2 | utime | U-mode may read `EDFTIME`, `EDFPHASE` and `EDFRUN`. |
| 3 | dm | The slots are ordered by deadline-monotonic priorities, not by EDF. Reads 0 and ignores writes without `EDF_DM`. |
| 31:16 | prescale | Cycles per tick, minus one. |

**Deadline-monotonic priorities.** With bit 3 set:

- the ready slot of the shortest relative deadline (`EDFDL`) is selected, the lowest
  slot among equals;
- it preempts a task of longer relative deadline, or of the same one in a higher slot.
  Bit 1 has no effect;
- there is no server: an event-driven release's deadline is its time plus `EDFDL`. The
  slot's next release still waits for it, so that an event-driven task runs at most
  once in each `EDFDL`, as in Escapement.

`EDFABS` still gives the absolute deadline. The overruns, the budgets and the early
release are as under EDF. A slot takes
its order as it is released: write bit 3 before any release, and `EDFDL` before the
slot's own. Software that needs the mode reads the bit back.

Any write to `EDFCTRL` restarts the count of cycles toward the next tick, and sets the
unit's trap level to 0 ([Overruns and budgets](#overruns-and-budgets)). Software
writes it outside any trap.

### EDFTIME (0xbc1)

The time: a 32-bit count of ticks, one tick every `prescale + 1` cycles while enabled.
Writing it sets the time, and the total bandwidth server's last deadline with it.

Times are 32 bits and wrap. A time *a* is before *b* when *a − b*, as a signed number,
is negative: comparisons hold as long as no two times compared are 2^31 ticks apart or
more. A period must therefore stay below 2^31 ticks.

### EDFPHASE (0xbce)

The cycles elapsed since the last tick, 0 to `prescale`. With `EDFTIME` it places an
instant to the cycle.

### EDFLEAD (0xbcd)

Bits 15:0: the number of ticks by which a periodic slot is released before its
arrival. Its absolute deadline still counts from the arrival. 0 turns early release
off. It does not apply to event-driven releases.

An early release that finds the slot still active waits for the arrival, and counts as
an overrun only then.

## Slot registers

`EDFARR`, `EDFPER`, `EDFDL`, `EDFABS`, `EDFCFG`, `EDFBUD`, `EDFUSED`, `EDFMAX`
and `EDFMK` address the slot whose number `EDFSEL` holds.

### EDFSEL (0xbc2)

The slot number, read back in bits 3:0. Writing a number of `EDF_SLOTS` or more
selects no slot: the slot registers then ignore writes and read 0.

`EDFSEL` is one register shared by all code. Tasks that preempt each other must not
interleave their use of it: the kernel writes it before the start, or with interrupts
off. A debugger that changes it must put it back.

### EDFARR (0xbc3)

For a periodic slot, the next arrival, in ticks. The unit moves it one period on at
each arrival, released or skipped. For an event-driven slot, the time of its last
release, which the unit writes.

### EDFPER (0xbc4)

The period in ticks. An event-driven slot does not use it; the kernel writes 0.

### EDFDL (0xbc5)

The relative deadline in ticks. For an event-driven slot it is the workload the total
bandwidth server adds: the task's execution time over the share of the processor left
to event-driven tasks. Under deadline-monotonic priorities
([`EDFCTRL`](#edfctrl-0xbc0) bit 3) it is the slot's order too, and no server adds it.

### EDFABS (0xbc6)

The absolute deadline of the slot's current or last instance: the arrival plus
`EDFDL` for a periodic slot, the server's deadline for an event-driven one, or, with
`EDFCTRL` bit 3 set, its release plus `EDFDL`.

### EDFCFG (0xbc7)

| Bits | Name | Access | Meaning |
|---|---|---|---|
| 0 | periodic | RW | The unit releases the slot at each arrival. |
| 1 | ready | RO | Released and not yet claimed. |
| 2 | active | RO | Released and not yet ended: ready, or on the stack. |
| 3 | pending | RO | An event-driven release waits for the slot's previous deadline. |
| 4 | signal | RO | An event-driven release is kept for the end of the instance. |
| 5 | clear | WO | Written 1, clears `pending` and `signal`; reads 0. |

Clearing bit 0 stops further releases of a periodic slot; an instance under way ends
as usual. It does not clear `pending` or `signal`: bit 5 does, so that writing 0x20
deletes an event-driven slot as writing 0 deletes a periodic one. No release reaches an
event-driven slot after the write, even one waiting whose deadline comes in the cycle of
the write; a periodic slot's arrival in that cycle still releases it, whichever of the
two is written, unless it is optional ([EDFMK](#edfmk-0xbd8)): any write of `EDFCFG`,
`csrs` and `csrc` included, drops the slot's optional instance and ends its trial. An
instance already released, ready or running, still runs to its end, and the slot is free once `active` falls. A set of `EDFCFG` (`csrs`) clears the two
flags if bit 5 is among the bits it names; one of other bits, or a clear (`csrc`),
writes back bit 5 as read, 0, and leaves them.

### EDFBUD (0xbd4)

The slot's budget in cycles, `EDF_BUDGET_BITS` wide. 0 means no budget: the cycles are
still counted, and no bit is set. The unit loads the budget at the claim, so a change
takes effect at the slot's next instance.

### EDFUSED (0xbd5)

The cycles the slot's instance has run: of the instance under way if there is one, on
top of the stack or preempted, else of the last one that ended.

### EDFMAX (0xbd6)

The highest count among the slot's instances that ended. The unit raises it at
`EDFDONE`; software writes it to set or clear it.

The counts of `EDFUSED`, `EDFMAX` and `EDFRUN` saturate at 2^`EDF_BUDGET_BITS` − 1:
with 24 bits, 0.9 s at 18.75 MHz and 112 ms at 150 MHz. A count at that value means
"at least that".

## Claiming and ending a task

The unit keeps a stack of running tasks. Among the ready slots it selects the one with
the earliest absolute deadline, the lowest slot number winning a tie, or orders them as
[`EDFCTRL`](#edfctrl-0xbc0) bit 3 says. The selection
is registered, so it is one cycle old.

The selected slot *preempts* when the stack is not full and:

- the stack is empty; or
- its deadline is before that of the task on top; or
- its deadline equals it and `EDFCTRL` bit 1 is set.

These are EDF's rules; `EDFCTRL` bit 3 changes the last two.

While a slot preempts and the stack holds *d* tasks, the unit raises its interrupt
line *d* ([Interrupts](#interrupts)).

### EDFNEXT (0xbc9)

Reading it claims: if the selected slot still preempts, the unit pushes it on the
stack, clears its ready flag, loads its budget, and returns its number. If nothing
preempts, the read returns 0x80000000 and changes nothing.

### EDFDONE (0xbca)

Writing any value pops the task on top and ends its instance: its active flag falls,
its count goes to `EDFUSED`, and to `EDFMAX` if higher. With the stack empty the write
does nothing. If a release was kept for the slot (`signal`), the unit takes it now,
as if `EDFREL` were written at that moment.

A read returns the stack: its depth in bits 4:0, and the slot on top in bits 11:8 (0
when the stack is empty).

### EDFSTART (0xbcf)

For the task on top: its arrival if it is periodic, the time of its release if it is
event-driven. 0 when the stack is empty. A handler that claimed a slot released early
waits until `EDFTIME` reaches `EDFSTART` before it calls the task.

### EDFRUN (0xbd7)

The cycles counted so far for the task on top; 0 when the stack is empty.

## (m,k)-firm slots

With `EDF_MK`, a periodic slot can have *m* mandatory arrivals of any *k* consecutive
ones, the others being optional. [mk-firm.md](mk-firm.md) gives the reasons, and the
handler that a kernel needs, which the test kernel of `sw/edf` has.

### EDFMK (0xbd8)

For the slot of `EDFSEL`: *m* in bits 7:0, *k* in 15:8, an accumulator in 23:16. An
arrival adds *m* to the accumulator and is mandatory if the sum reaches *k*, which is
then taken from it. An accumulator of *k* − 1 makes the next arrival mandatory. With all
three at 0, as after reset, every arrival is. Write it while the slot is not periodic: a
write in the cycle of an arrival replaces what the arrival adds. `EDFCFG` does not clear
it.

A mandatory arrival releases the slot as any periodic one. An optional one sets its
absolute deadline and leaves it waiting, neither ready nor active, until `EDFOPT` admits
or drops it, a write of the slot's `EDFCFG` clears it, or the slot's next arrival
replaces it, which is no overrun. An arrival that finds the slot active overruns as
usual, and counts in the pattern.

While a slot waits, none is ready and the stack is empty, the unit raises the last of
its 16 lines.

### EDFOPT (0xbd9)

A read returns the waiting slots in bits 15:0, and in bit 31 whether the trial stands. A
write takes a slot in bits 3:0 and an order in bits 5:4; `csrrs` and `csrrc` write their
operand as it is.

| Order | Effect |
|---|---|
| 1, try | opens the trial of a waiting slot, which the slot's next arrival ends, whatever it is |
| 2, admit | the slot becomes ready and active, with the deadline of its arrival, if its trial stands and no slot is ready; ends the trial |
| 3, drop | the slot waits no more, if its trial stands; ends the trial |

An arrival in the same cycle as the order wins. Bit 6, written alone or with an order,
takes the handler that writes it out of the trap level the budgets compare with the
depth, so that a task preempting it is charged; bit 7 puts it back before its `mret`.
Both are written with interrupts off.

### EDFSRV (0xbda)

The server's last deadline. It follows the time one cycle late, so that it may read one
tick behind it in the first cycle of a tick ([`EDFREL`](#edfrel-0xbcb)).

## Releasing an event-driven task

### EDFREL (0xbcb)

Writing a slot number releases that event-driven slot. The unit ignores the write for
a periodic slot, or a number of `EDF_SLOTS` or more. `csrrs` and `csrrc` on `EDFREL`
write their operand as it is, as `csrrw` does; they do not merge it with the value
read.

A read returns the time, as `EDFTIME` does: `csrrw rd, EDFREL, rs` releases a slot and
gives the time the release counts from.

A total bandwidth server (TBS), shared by all slots, gives the deadline, except under
deadline-monotonic priorities ([`EDFCTRL`](#edfctrl-0xbc0)):

    deadline = max(time of the release, the server's last deadline) + EDFDL

The server's last deadline is one register, kept from falling behind the time. What
happens to a release depends on the slot's state:

| The slot is | The release |
|---|---|
| idle, its previous deadline passed | goes at once: the slot becomes ready |
| idle, its previous deadline still ahead | waits for that deadline (`pending`); the unit then makes it |
| active, or already `pending` | is kept (`signal`), and made when the instance ends |
| already holding a kept release | is lost |

The unit makes one event-driven release per cycle: that of `EDFREL` or `EDFDONE`
first, then the waiting slot of lowest number.

## Overruns and budgets

### EDFOVR (0xbc8)

| Bits | Meaning |
|---|---|
| 15:0 | Overruns, one bit per slot: an arrival found the slot still active. |
| 31:16 | Budgets spent, one bit per slot: the instance ran its first cycle past `EDFBUD`. |

While any bit is set, the unit raises the core's timer interrupt, `mip.MTIP`. Writing
1 to a bit clears it. Use `csrw`: `csrs` writes back the bits it reads, and so clears
them all, and `csrc` clears all but those it names.

**Overruns.** A periodic slot still active when its next arrival comes overruns. The
unit sets its bit, skips that release, and moves the arrival one period on. The
instance under way keeps its deadline. An overrun that comes in the cycle software
clears the bit is not lost.

**Budgets.** The unit counts a cycle for the task on top when all three hold:

- the core's trap level equals the depth of the stack. The unit counts trap entries
  less `mret`s itself (an `ecall` from U-mode and an `mret` with KEEP count for
  neither, [below](#mwindows-and-the-register-windows)), and with `EDF_MK` moves it by
  `EDFOPT`'s bits 6 and 7;
- the task's arrival has come (`EDFTIME` has reached `EDFSTART`), so the wait of an
  early release does not count;
- the debugger does not halt the core.

The first cycle counted past the budget sets the slot's bit, once per instance. Only
the task on top counts: a claim saves its count with the preempted slot, and
`EDFDONE` restores it.

## Interrupts

**External lines.** The unit drives 16 external interrupt lines of Xh3irq, from
`EDF_IRQ_BASE`. Line *d* is high while a slot preempts and the stack holds *d* tasks.
The kernel gives line *d* the Xh3irq priority *d*. The handler of line *d* then runs
at preemption level *d* + 1: line *d* + 1 can preempt it, lower lines cannot.

With `EDF_MK`, line 15 is also high while an optional instance waits, no slot is ready and
the stack is empty. A kernel that uses the (m,k)-firm slots gives it the priority 0, and
line *d* the priority *d* + 1, so that any task preempts the admission test.

**Timer interrupt.** `mip.MTIP` is the OR of the core's timer input and "any bit of
`EDFOVR` set".

## MWINDOWS and the register windows

With `REGFILE_WINDOWS` above 1, the register file holds that many windows of 32
registers. `sp`, `gp` and `tp` are shared by all windows.

### MWINDOWS (0xbcc)

| Bits | Name | Meaning |
|---|---|---|
| 0 | enable | Traps switch windows. Off at reset. |
| 1 | KEEP | The next `mret` is no trap's exit: it moves no window, no trap level and no Xh3irq context. That `mret` clears the bit, and so does any trap's entry. |
| 2 | overflow | Sticky: set when the window pointer wraps, a trap entry at the last window or an `mret` at the first. Writing 0 to the bit clears it. It raises no trap. |

With bit 0 set:

- every trap entry moves to the next window, except an `ecall` from U-mode (cause 8),
  which stays in the caller's window so that its handler reads the arguments in `a0`
  to `a7` and writes the result in `a0`;
- every `mret` moves back one window, except one with KEEP set.

The trap level of Xh3edf and the preemption context of Xh3irq (`meicontext`) follow
the same two exceptions, whether windows are enabled or not: the U-mode `ecall`
pushes neither, an `mret` with KEEP pops neither.

Instructions already in the last pipeline stages keep the window they started in:
their result is written there, and forwarded only to instructions of the same window.

Software enables the windows with no trap active, and keeps them enabled. Traps must
not nest more than `REGFILE_WINDOWS` − 1 deep. With bit 0 clear, software written for
a single register file runs unchanged.

KEEP exists only on a core with U-mode. The kernel sets it with `mstatus.MIE` clear,
just before an `mret` that enters a U-mode task, or one that returns from a system
call ([umode.md](umode.md)).

## Access from U-mode

With `EDFCTRL` bit 2 set, U-mode may read `EDFTIME`, `EDFPHASE` and `EDFRUN`. Every
other access to a register of this page from U-mode, and every write, is an illegal
instruction (cause 2).

## Under a debugger

- The time stops while the debugger halts the core, as `dcsr.stoptime`, which Hazard3
  reads as 1, says. The tick and the cycles toward it (`EDFPHASE`) both hold, so the
  time resumes at the cycle where it stopped: no slot is released and none overruns
  for the halt. A single step runs the time for the cycles of its instruction.
- The budget counts stop too.
- A debugger's read of `EDFNEXT` claims nothing.
- Debug mode moves no window. A halt and a resume leave KEEP alone.
- On the two-core SoC each core's unit stops with its own core, while TIMER0 stops
  when either is halted: after one core was halted, the two cores' `EDFTIME` differ by
  the length of the halt.

## Software sequences

The kernel of `sw/edf` (`edf.c`, `edf_a.S`) is the worked example. In outline:

**Create a periodic task** in slot *s*, with interrupts off or before the start:

    csrw EDFSEL, s
    csrw EDFPER, period
    csrw EDFDL,  deadline
    csrw EDFARR, first arrival
    csrw EDFMK,  (k - 1) << 16 | k << 8 | m
    csrw EDFCFG, 1

`EDFMK` is for a unit built with `EDF_MK` only: an illegal instruction on another. There,
write 0 for a task whose every instance is mandatory: the slot may keep the numbers of
the task it held before.

**Create an event-driven task**: the same with `EDFPER` 0, `EDFDL` the workload, and
`EDFCFG` left at 0. `csrw EDFREL, s` releases it.

**Start.** Give line `EDF_IRQ_BASE + d` the priority *d* in Xh3irq's `meipra` (with
(m,k)-firm slots, *d* + 1, and 0 for line 15: [Interrupts](#interrupts)) and
enable the 16 lines in `meiea`; set `mie.MEIE` and `mie.MTIE`; write `EDFCTRL` with
the cycles per tick minus one in 31:16 and bit 0 set; enable interrupts.

**The handler of the external interrupt**, for each of the 16 lines, but the last with
(m,k)-firm slots:

1. save what the trap needs (with windows: only `mepc`, `mstatus` and `meicontext`);
2. read `meinext`, which sets the preemption level to the line's;
3. read `EDFNEXT`; if bit 31 is set, nothing preempts: go to 7;
4. with `EDFLEAD` in use, wait until `EDFTIME` reaches `EDFSTART`, interrupts on;
5. call the task with interrupts on;
6. write `EDFDONE`, and go to 3: a task that now preempts the one below starts without
   leaving the handler;
7. restore and `mret`.

**The handler of the admission line**, the last, with (m,k)-firm slots: its steps are in
[mk-firm.md](mk-firm.md#in-the-kernel). It must admit or drop an instance: reading
`EDFNEXT` does not lower the line, which would call it again at once.

**The handler of the timer interrupt**: read `EDFOVR`, clear the bits read with
`csrw`, and for each call the budget hook (bits 31:16) or the overrun hook (15:0).

**A one-shot release at a given time**: write `EDFARR`, set `EDFCFG` to 1, and clear
`EDFCFG` in the instance. The instance has a periodic task's deadline, outside the
server.
