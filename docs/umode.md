# User mode for Escapement Forth: a design (2026-12-15)

Reviewed once (Fable, 2026-12-15); its findings are folded in below. Steps 1 to 4 are
built, and the Forth runs in U-mode by default (`make -C sw/forth`; `make machine` for
the M-mode build); see "Where it stands". This note says what the core, the kernel and
the Forth's platform change so that the Forth's words run in U-mode, the PMP keeping
them off the kernel, the scheduler and the other tasks. A word that goes wrong faults;
the kernel takes the fault, says so on the console and restarts the interpreter; the
real-time tasks see nothing.

## What runs in U-mode

Escapement Forth on the SoC (`sw/forth/platform_core.c`) has two kinds of code that run
words: the console, which is the kernel's idle loop (`_OSIdleHook`, depth 0, no EDF
task), and `SlotTask`, an EDF task per period that runs the words attached to it. Both
would run in U-mode. The kernel, its trap handlers and any task in C stay in M-mode.

## Why the core must change

With `MWINDOWS` set, every trap entry moves the window pointer `wp` up and every `mret`
moves it down (`hazard3_csr.v` drives `trap_push` and `trap_pop` from
`trapreg_update_enter` and `_exit`); Xh3edf's `trap_level` follows them, and a task is
charged its budget only while `trap_level == depth`. Running a task in U-mode needs
an `mret` into it from the handler that claimed it, and an `ecall` back. As things are:

- the `mret` pops: the task runs in the preempted code's window, and `trap_level` falls
  below `depth`, so the task is not charged;
- the `ecall` pushes: its handler cannot read the caller's `a0` to `a7`;
- dropping the console to U-mode at depth 0 with an `mret` wraps `wp` to 15;
- the `mret` also pops Xh3irq's preemption context when `meicontext.mreteirq` is set,
  as it is in a handler entered by an external interrupt (`hazard3_irq_ctrl.v`): the
  task would run at the preempted code's priority level. The EDF lines hide it, line
  d + 1 firing either way; the UART's line 33 and the spare lines would not.

A rule on privilege alone cannot replace a bit: an `mret` back to U-mode after a
preemption must pop, the one that launches a task must not. "An `mret` to U pops only
if `trap_level > depth`" would work without state, but ties the windows to Xh3edf and
to an invariant of the kernel.

## The core

1. **`MWINDOWS[1]`, KEEP.** When set, the next `mret` is no trap's exit: it moves
   neither `wp` nor `trap_level`, nor pops Xh3irq's context, and clears the bit. Any
   trap's entry clears it too, so that one the kernel takes meanwhile cannot leave it
   armed; it reads back in `MWINDOWS`. The kernel sets it with `MIE` off, just before
   an `mret` that enters a U-mode task or returns from a system call in the same window
   and level. Debug mode already keeps the push and the pop off
   (`debug_suppresses_trap_update`); KEEP is left alone by a halt and a resume.
2. **An `ecall` from U-mode (cause 8) pushes nothing.** Its handler runs in the
   caller's window and level: it reads the arguments in `a0` to `a7` and writes the
   result in `a0`; its cycles count against the caller's budget. Any other trap from
   U-mode, an interrupt or a fault, pushes as now.
3. **`MWINDOWS[2]`, a sticky overflow bit** (the review of 2026-12-15, item 7): set when
   a push finds `wp` at 15 or a pop finds it at 0, cleared by writing 0 to it. Not a
   trap; the kernel can check it.
4. **The scheduler's time readable from U-mode.** A bit, as `mcounteren` opens the
   counters, lets U-mode read `EDFTIME`, `EDFPHASE` and `EDFRUN`, read only. The Forth
   reads the time in `ForthNow` at every word it measures, three CSR reads today; a
   system call each would cost some 30 cycles.

All four sit in `hazard3_csr.v` and `hazard3_edf.v`, outside the paths that limit the
clock. Nothing changes while `MWINDOWS` is off, nor in code that stays in M-mode.

## The PMP on the FPGA

Four dynamic regions, as now (`sim/rp2350/config_rp2350.vh`; eight cost about 10 % of
the clock, 2026-12-15). The lowest-numbered region that matches decides
(`hazard3_pmp.v`, `check_d_match`).

Hazard3 v1.0-rc1 takes a region's R from bit 2 of its `pmpcfg` byte and X from bit 0,
the other way round from the privileged spec: the RP2350's erratum E6, which the core
keeps, the bench modelling that chip. Software sets them as the core reads them: 0x1e
for RW (NAPOT), 0x1d for R and X, 0x1c for R alone. `UpmpCheck` found it, a load from
region 1 refused where a jump into it ran (2026-12-16).

| Region | What | Access from U |
|---|---|---|
| 0 | Escapement's stack guard, 1 KB below the M-mode stack, `PMPCFGM0` | none (M-mode too) |
| 1 | The Forth's data, 32 KB at 0x20008000: the U stack at its bottom, then its arrays and globals (`Code`, `Dictionary`, `Names`, the console's buffers: 29,248 bytes of `.bss` today) | RW |
| 2 | The low 32 KB at 0x20000000: all the code (22 KB today), the read-only data, the kernel's data and the M-mode stack | R and X |
| 3 | The peripherals, 0x40000000 to 0x400fffff, 1 MB | RW |
| 4-7 | off for good (`PMP_HARDWIRED`), as now | none |
| 8-10 | the RP2350's hardwired ROM, peripherals and SIO, U-mode RWX: off on the FPGA | none |

The SoC's 64 KiB split in two NAPOT halves: the linker script puts the code, then the
kernel's data, then the guard and the M-mode stack in the low half, and the Forth's
data in a section of its own at the high half. What U-mode may not do is write the
kernel's state; it can read it, the kernel's data and the M-mode stack in region 2,
which is not worth a region to stop. It runs the kernel's code with its own rights: a
CSR access traps. Region 1 has no X: the Forth's `Code` is threaded code, data to the
core. Region 3 is wider than the Forth needs: it opens TIMER0 and the watchdog as well
as the UART, the I2C controllers and the chip's registers that `i2c.fs` reaches, so a
word could stop the watchdog. The Forth's own check (`ForthMemory`) still filters
every `@` and `!`; region 3 only backs it against a bug of the virtual machine, and
narrowing it costs a region there is not: the isolation holds against a wild pointer,
not against a deliberate `!` to the watchdog. `ForthMemory` must refuse writes to the
low half, so that one gives a Forth error rather than a fault.

The high half is the tight one: 32 KB less the Forth's 29.2 KB leaves 3.5 KB for the U
stack, which the console and the slots' words nested on it share, where they have
about 14 KB today. Its high-water mark is to be measured first; `FORTH_CODE`, 16 KB,
can give 2 to 4 KB. The U stack sits at the bottom of region 1, so that an overflow
runs into region 2, which U-mode cannot write, and faults instead of eating `Code`. The
low half has some 10.7 KB to spare after the code. The Forth's sources build in one
call of gcc today (`sw/forth/Makefile`), so the split needs named objects or section
attributes; `_EDFTasks` and the hooks stay in the low half.

Regions 8 to 10 off is a departure from the RP2350. Machine mode does not use them:
Escapement and its port see no difference.

## The kernel (`sw/edf/edf_a.S`, `edf.c`)

- **Tasks in U-mode.** A bit in `_EDFTasks` (bit 0 of the entry address, free since
  code is 2-byte aligned) marks one. The handler, having claimed it, pushes `mepc`,
  `mstatus`, `MEICONTEXT` and `mscratch` on the M-mode stack (not in `s0` to `s2`,
  which the task shares and may change), sets `a0` to the argument, `ra` to a
  trampoline that does `ecall` "done", `mepc` to the entry, `MPP` to U, `sp` to the U
  stack's top, KEEP, and returns. Clearing the other registers is pointless: U-mode
  reads the kernel's memory anyway. "done" is taken only when a launch frame is on
  the M-mode stack (depth != 0 and the slot on top a U-mode task); from the console, or
  forged, it is a fault. Then the handler pops what it pushed, writes `EDFDONE` and
  claims the next, as today.
- **Two stacks.** `sp` is not windowed. In M-mode `mscratch` always holds the U stack's
  current top, set to the top of region 1 before interrupts go on. Every trap from
  U-mode swaps them, `csrrw sp, mscratch, sp`, when `MPP` is U; a U-mode task launched
  over a preempted U-mode one starts at that one's `sp`, which may lie below M-mode
  tasks in between, and the launch frame keeps `mscratch` for "done" to restore. After
  any trap from U-mode the kernel trusts only `sp` from `mscratch`, the CSRs and its
  own frame: never `ra`, `s0` to `s11`, `gp` or `tp`, and never a U-mode `sp`. The
  kernel stays without gp-relaxation: `edf.ld` defines no `__global_pointer$` and
  `_start` sets no `gp` today.
- **The console** drops to U-mode once, at start, with KEEP: depth 0, window 0.
- **`mstatus.TW`** set: `wfi`, `h3.block` and `h3.unblock`, which wakes both cores,
  trap in U-mode instead of running (`hazard3_decode.v`).
- **Faults from U-mode** (cause 1, 2, 5, 7, ...) push as usual. The handler, a window up,
  records the cause and `mepc` in a kernel variable, which U-mode can read, sets
  `mepc` to a stub in U code, forces `MPIE` and `MEIE` on, and returns. The slots' stub
  touches no stack, `li a0, 0; ecall`: the task ends as if it had finished, and the
  platform detaches the word and undoes `InSlot`, which would otherwise mute the
  console. The console's stub reloads `sp` first, the likeliest fault being a stack
  overflow, then restarts the interpreter, which prints the fault. A fault with
  `mepc` inside a stub ends the task for good, or it would loop. `mtval` gives
  nothing more, it seems: the cause and `mepc` are what there is.
- **A budget spent in U-mode ends the task.** `_EDFOverrun` counts and returns today,
  and the Forth's own cut at NEXT can no longer be trusted. On the budget bit of the
  slot on top, the kernel sends that U-mode task to its stub: at once when `MPP` is U,
  or through a flag checked on the return path when the timer interrupt came in a
  handler above it. The console has no slot, so no budget: see the open questions.
- **System calls** the Forth needs: masking interrupts, which the Forth's own
  `slots.c` does around its bookkeeping (`Measure`, with `ForthMask`), not only the
  platform around its ring. The call clears `mie.MEIE` alone: the timer's interrupt,
  which brings the budget's end, still comes, so a masked section that faults or
  loops is still cut. `MPIE` and `MEIE` are set again on every way to a stub. The
  time needs no call (core, item 4), nor the overruns: U-mode reads `Overruns` in the
  kernel's data.

## Cost, guesses to measure

- The core: a few LUTs, no change to the clock.
- A U-mode task's start: about 10 cycles more than an M-mode one (the CSRs and
  `mscratch` pushed, the stack swap); its end: an `ecall` and the frame popped, about
  15, no `mret`.
- M-mode tasks: the test of `MPP` at the handler's entry and that of the U bit before
  `jalr`, about 4 cycles. Measured on `tb-edfw` (2026-12-16), built with `EDF_UMODE`:
  `LatencyEDFW` 26.0 cycles instead of 22.0, `LatencyTickW` 25.0 instead of 20.0,
  `LatencyTickWL` 11.0 instead of 8.3. The stacks are swapped out of line, so that from
  M-mode no branch is taken; in line, `LatencyEDFW` was 28.4. Built without
  `EDF_UMODE`, nothing changes.

## Steps

1. The core: KEEP, the `ecall` that pushes nothing, the overflow bit, the time readable
   from U-mode, with a bench that checks `wp`, `trap_level` and `meicontext` across the
   cases: trap from M, from U, `ecall` from U, `mret` with and without KEEP, KEEP
   cleared by a trap, faults, a debugger halt and step across a KEEP `mret`. Mutants
   of KEEP and of the `ecall` in `tools/edf_mutants.sh`.
2. The PMP's regions 8 to 10 off under `ESCAPEMENT_FPGA` (their cfg hardwired to 0, or
   `PMP_REGIONS` 4, which may win back some clock); a U-mode PmpCheck: each custom
   CSR, `mret`, `wfi` and `h3.block` from U, a store to the low half, a jump into
   region 1.
3. The kernel: U-mode tasks, the two stacks, faults and stubs, budgets, "done" checked,
   the masking call. Tests: U over U with `sp` checked, "done" from the console, a fault
   in a stub, a budget's end while masked.
4. The Forth: the U stack's high-water mark first, then the console and `SlotTask` in
   U-mode, the linker script, `ForthMemory` refusing the low half.
5. All the checks, `MWINDOWS` off included; the latencies of M-mode tasks must move by
   the two tests alone.

## Where it stands (2026-12-16)

- **Step 1, the core:** built in `hazard3_csr.v` and `hazard3_edf.v`. `MWINDOWS` reads
  back its three bits; an `ecall` from U-mode moves neither the window, nor the level,
  nor Xh3irq's context, which the controller now sees only through `trap_push` and
  `trap_pop`; `EDFCTRL[2]` opens the time to U-mode. `sw/edf/UmodeCheck.S` checks the
  cases on `tb-edfw`, twelve checks; `tools/check_umode.py` reads its results, and six
  mutants in `tools/edf_mutants.sh` break KEEP, the `ecall`, the overflow bit, Xh3irq's
  pop and the time's opening one at a time. Not checked yet: a debugger's halt and
  step across a KEEP `mret`.
- **Step 2, the PMP:** regions 8 to 10 read as off under `ESCAPEMENT_FPGA`.
  `sw/edf/UpmpCheck.S` passes on the SoC: the twelve traps above in order, two more for
  a load and a store where no peripheral answers, and the word written to region 1
  read back. It found the RP2350's erratum E6 (above).
- **Step 3, the kernel:** built in `edf_a.S` and `edf.c` under `EDF_UMODE`, as above,
  with these choices. A system call is `ecall` with its number in `a0`: 0 the task's
  end, 1 the mask (it answers whether the interrupts were on), 2 the unmask, 3 the
  pins (`EDFUserPins`, 2026-12-16): with `a1` 0 it answers SIO's GPIO_IN, else it
  writes `a2` to the register of SIO at `a1`, one of GPIO_OUT's SET, CLR and XOR and
  GPIO_OE's SET and CLR, and answers 0, or -1 for another offset. It changes `a0`,
  `t0` and `t1` and nothing else, and uses no stack. The stub of a task
  is its return, `_EDFUserEnd`; the stub of the code under the tasks is
  `EDFUserStub`, set by the platform. `EDFUserFault` keeps the count, the cause, the
  `mepc` and `EDFDONE` of the last fault. The flag for a budget spent while a handler
  above the task runs is not needed: a task is charged only at its own level, so the
  timer's interrupt comes in the task, or right after a system call it was in.
  `sw/edf/CheckUser.c` runs four U-mode tasks and one M-mode task over U-mode code on
  `tb-edfw`: a U-mode task over another, with `sp` checked; 27 faults, each ending its
  task; 14 instances cut at their budget while masked; the mask held and let go; the
  end call at depth 0, a fault, restarting the code under the tasks. Built without
  `EDF_UMODE`, the handler is the same instructions as before. `EDFUserFaultHook`, a
  function the platform sets, is called in M-mode at each fault, on the M-mode stack.
- **Step 4, the Forth:** `make -C sw/forth` builds `build/forth.elf` with
  `forth_u.ld`, each source an object of its own so that the Forth's data go to the high
  half: 23 KiB of code and 150 bytes of the kernel's data in the low half, the M-mode
  stack above them; a 4 KiB U-mode stack and 27 KiB of the Forth's data in the high
  half, 1.6 KiB to spare. `FORTH_CODE` is 3,584 cells there, 14 KiB, 2 KiB less. The
  deepest the stack went, measured on the M-mode build's sessions: 816 bytes for the
  console's, 1,016 with the I2C examples, 1,108 with the display's, a quarter of the
  4 KiB. `ForthMask` and `ForthUnmask` are the system calls; `ForthMemory` lets the
  Forth read all of the SRAM and write only the high half above the U-mode stack. The
  platform's hook stops the word of a slot that faulted through `SlotsRestarted`, as a
  restart of the core does on the Pico, which also forgets which words the slots below
  run: a restart then would stop none of them. A fault at the console goes to a stub
  that takes the stack again and runs `abort`, whose error empties the stacks and undoes
  a definition under way. `check_forth.py --faults`, with a word `CRASH` built in by
  `UEXTRA=-DCHECK_FAULTS`, makes both faults and checks the console goes on. Each slot's
  task has a kernel budget of half its period, under the Forth's own check at NEXT: a
  word of C stuck in a slot, which never reaches NEXT, is cut there, its task ended
  before its deadline, and the platform's budget hook stops it as after a fault; the
  console says so. `--faults` checks that too, with a word `HANG`.

## Open questions

- The console, which has no budget at depth 0: a word stuck in a loop of C there
  still holds it, the slots going on. A Ctrl-C the kernel takes on the UART's
  interrupt would free it; not done yet.
- Whether U-mode tasks other than the Forth's are worth it now: each would need its own
  data region, and there are none left.
