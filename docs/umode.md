# User mode

Tasks can run in U-mode, behind the PMP. The first user is Escapement Forth on the
SoC: its words run in U-mode, and the PMP keeps them off the kernel, the scheduler and
the other tasks. A word that goes wrong faults; the kernel takes the fault, says so
on the console and restarts the interpreter; the real-time tasks see nothing.

This page describes what the core, the kernel and the Forth's platform do for that,
and why. The bits of `MWINDOWS` and `EDFCTRL` it uses are specified in the
[Xh3edf reference](xh3edf.md).

- [What runs in U-mode](#what-runs-in-u-mode)
- [Why the core had to change](#why-the-core-had-to-change)
- [The core](#the-core)
- [The PMP on the FPGA](#the-pmp-on-the-fpga)
- [The kernel](#the-kernel)
- [Escapement Forth in U-mode](#escapement-forth-in-u-mode)
- [Cost](#cost)
- [The four steps](#the-four-steps)
- [How it is checked](#how-it-is-checked)
- [Limits and open questions](#limits-and-open-questions)

## What runs in U-mode

Escapement Forth on the SoC (`sw/forth/platform_core.c`) has two kinds of code that
run words:

- the console, which is the kernel's idle code (`OSSetUserIdle`, depth 0, no EDF task);
- `SlotTask`, an EDF task per period that runs the words attached to it.

Both run in U-mode. The kernel, its trap handlers and any task in C stay in M-mode.

`make -C sw/forth` builds the U-mode Forth (`build/forth.elf`); `make -C sw/forth
machine` builds it all in M-mode instead (`build-m/forth.elf`). The Forth runs
over Escapement's own kernel on Xh3edf, built with `BUDGET=1 UMODE=1 WINDOWS=1`. This
repository's kernel, `sw/edf`, which it ran over until 2026-12-22, has the same support
when built with `EDF_UMODE`, which needs `EDF_WINDOWS`.

## Why the core had to change

With `MWINDOWS` set, every trap entry moves the window pointer `wp` up and every
`mret` moves it down (`hazard3_csr.v` drives `trap_push` and `trap_pop`). Xh3edf's
trap level follows them, and a task is charged its budget only while the trap level
equals the stack's depth. Running a task in U-mode needs an `mret` into it from the
handler that claimed it, and an `ecall` back. Without a change:

- the `mret` pops: the task runs in the preempted code's window, and the trap level
  falls below the depth, so the task is not charged;
- the `ecall` pushes: its handler cannot read the caller's `a0` to `a7`;
- dropping the console to U-mode at depth 0 with an `mret` wraps `wp` to 15;
- the `mret` also pops Xh3irq's preemption context when `meicontext.mreteirq` is set,
  as it is in a handler entered by an external interrupt (`hazard3_irq_ctrl.v`): the
  task would run at the preempted code's priority level. The EDF lines hide it, line
  *d* + 1 firing either way; the UART's line 33 and the spare lines would not.

A rule on privilege alone cannot replace a bit: an `mret` back to U-mode after a
preemption must pop, the one that launches a task must not. "An `mret` to U pops only
if the trap level is above the depth" would work without state, but ties the windows
to Xh3edf and to an invariant of the kernel.

## The core

Four changes, in `hazard3_csr.v` and `hazard3_edf.v`, outside the paths that limit the
clock. Nothing changes while `MWINDOWS` is off, nor in code that stays in M-mode.

1. **`MWINDOWS[1]`, KEEP.** When set, the next `mret` is no trap's exit: it moves
   neither `wp` nor the trap level, nor pops Xh3irq's context, and clears the bit.
   Any trap's entry clears it too, so that one the kernel takes meanwhile cannot leave
   it armed; it reads back in `MWINDOWS`. The kernel sets it with `MIE` off, just
   before an `mret` that enters a U-mode task or returns from a system call in the
   same window and level. Debug mode already keeps the push and the pop off
   (`debug_suppresses_trap_update`); KEEP is left alone by a halt and a resume.
2. **An `ecall` from U-mode (cause 8) pushes nothing.** Its handler runs in the
   caller's window and level: it reads the arguments in `a0` to `a7` and writes the
   result in `a0`; its cycles count against the caller's budget. Any other trap from
   U-mode, an interrupt or a fault, pushes as usual. Xh3irq's controller sees traps
   only through `trap_push` and `trap_pop`, so its context follows the same rule.
3. **`MWINDOWS[2]`, a sticky overflow bit.** Set when a push finds `wp` at 15 or a pop
   finds it at 0, cleared by writing 0 to it. It is not a trap; the kernel can check
   it.
4. **The scheduler's time readable from U-mode.** `EDFCTRL[2]`, as `mcounteren` opens
   the counters, lets U-mode read `EDFTIME`, `EDFPHASE` and `EDFRUN`, read only. The
   Forth reads the time in `ForthNow` at every word it measures, three CSR reads; a
   system call each would cost some 30 cycles.

## The PMP on the FPGA

The SoC has four dynamic PMP regions (`sim/rp2350/config_rp2350.vh`); eight cost
about 10 % of the clock. The lowest-numbered region that matches decides
(`hazard3_pmp.v`).

| Region | What | Access from U |
|---|---|---|
| 0 | Escapement's stack guard, 1 KB below the M-mode stack, `PMPCFGM0` | none (M-mode too) |
| 1 | The SRAM's last 8 KiB, at 0x2000e000, or its last 32 KiB with `SDRAM=words` or `far`: the U-mode stack at its bottom, then the Forth's globals and the console's buffers, and whatever of its arrays `SDRAM=` keeps in the SRAM ([sw/forth/README.md](../sw/forth/README.md#memory)) | RW |
| 2 | The SRAM and its mirrors, 256 MiB at 0x20000000, region 1 matching first: all the code, the read-only data, the kernel's data and the M-mode stack | R and X |
| 3 | All below 0x80000000 that the others leave: the flash's XIP and the SDRAM, for `SAVE`'s store (the XIP refuses a write with ERROR) and the Forth's arrays, and the peripherals | RW |
| 4-7 | off for good (`PMP_HARDWIRED`) | none |
| 8-10 | the RP2350's hardwired ROM, peripherals and SIO, U-mode RWX on the chip: off on the FPGA | none |

**The RP2350's erratum E6.** Hazard3 v1.0-rc1 takes a region's R from bit 2 of its
`pmpcfg` byte and X from bit 0, the other way round from the privileged
specification. This is the RP2350's erratum E6, which the core keeps, the bench
modelling that chip. Software sets the bits as the core reads them: 0x1e for RW
(NAPOT), 0x1d for R and X, 0x1c for R alone.

**Two parts.** Region 1, a NAPOT region at the top of the SRAM, overrides region 2,
which covers the whole of it: no third region is needed for the kernel's part, and its
size is not a power of two. The linker script (`sw/forth/forth_u.ld`) puts the code,
then the kernel's data, then the guard and the M-mode stack below region 1, and the
Forth's data in a section of its own in it. Until 2026-12-17 the two were halves, 32
KiB each. On the board that day, with 8 KiB: a store from the console to the SRAM's
start and just below region 1 each faulted, the console going on, and `i2c.fs`,
`hub.fs` and `oled.fs` ran with no error; in `soc_sim`, `tools/check_forth.py
--faults` passed.

- What U-mode may not do is write the kernel's state. It can read it, the kernel's
  data and the M-mode stack in region 2, which is not worth a region to stop.
- U-mode runs the kernel's code with its own rights: a CSR access traps.
- Regions 0 and 1 have no X: the Forth's `Code` is threaded code, data to the core.
- The U-mode stack sits at the bottom of region 1, so that an overflow runs into
  region 2, which U-mode cannot write, and faults instead of eating the Forth's data.

The table is that of Escapement's kernel, as the Forth sets it. The one of `sw/edf`
gave the XIP and the SDRAM region 0, without a guard, and the peripherals region 3.

**Region 3 is wider than the Forth needs.** It opens TIMER0 and the watchdog as well
as the UART, the I2C controllers and the chip's registers that `i2c.fs` reaches, so a
word could stop the watchdog. The Forth's own check (`ForthMemory`) still filters
every `@` and `!`; region 3 only backs it against a bug of the virtual machine, and
narrowing it costs a region there is not. The isolation holds against a wild pointer,
not against a deliberate `!` to the watchdog. SIO is outside every region: U-mode
reaches the pins through a system call.

**Regions 8 to 10 off** is a departure from the RP2350, under `ESCAPEMENT_FPGA` only.
Machine mode does not use them: Escapement and its port see no difference.

## The kernel

In `sw/edf/edf_a.S` and `edf.c`, under `EDF_UMODE`. Built without it, the handler is
the same instructions as before. Escapement's kernel follows the same design under its
own names (`Escapement_Xh3edf_a.S` and `docs/api.md` there, "On escapement-core's
Hazard3"); `sw/edf`'s remains for the checks of this directory.

**Tasks in U-mode.** Bit 0 of a task's entry address in `_EDFTasks`, free since code
is 2-byte aligned, marks a U-mode task (`EDF_USER_TASK` in `edf.h`). The handler,
having claimed it:

1. pushes `mepc`, `mstatus`, `MEICONTEXT` and `mscratch` on the M-mode stack (not in
   `s0` to `s2`, which the task shares and may change);
2. sets `a0` to the argument, `ra` to a trampoline that makes the "end" call
   (`_EDFUserEnd`), `mepc` to the entry, `MPP` to U, `sp` to the U-mode stack's top;
3. sets KEEP and returns with `mret`.

Clearing the other registers is pointless: U-mode reads the kernel's memory anyway.
The "end" call is taken only when a launch frame is on the M-mode stack (the depth is
not 0 and the slot on top is a U-mode task); from the console, or forged, it is a
fault. Then the handler pops what it pushed, writes `EDFDONE` and claims the next.

**Two stacks.** `sp` is not windowed. In M-mode `mscratch` always holds the U-mode
stack's current top, set to the top of region 1 before interrupts go on
(`EDFSetUserStack`). Every trap from U-mode swaps them, `csrrw sp, mscratch, sp`, when
`MPP` is U. A U-mode task launched over a preempted U-mode one starts at that one's
`sp`, which may lie below M-mode tasks in between, and the launch frame keeps
`mscratch` for the "end" call to restore.

After any trap from U-mode the kernel trusts only `sp` from `mscratch`, the CSRs and
its own frame: never `ra`, `s0` to `s11`, `gp` or `tp`, and never a U-mode `sp`. The
kernel stays without gp-relaxation: `edf.ld` defines no `__global_pointer$` and
`_start` sets no `gp`.

**The code under the tasks** drops to U-mode once, at start, with KEEP: depth 0,
window 0 (`EDFEnterUser`).

**`mstatus.TW`** is set: `wfi`, `h3.block` and `h3.unblock`, which wakes both cores,
trap in U-mode instead of running (`hazard3_decode.v`).

**Faults from U-mode** (cause 1, 2, 5, 7, ...) push a window as usual. The handler, a
window up, records the fault in `EDFUserFault` (the count, the cause, `mepc` and
`EDFDONE`), which U-mode can read, calls `EDFUserFaultHook` if the platform set one,
in M-mode on the M-mode stack, sets `mepc` to a stub in U-mode code, forces `MPIE` and
`MEIE` on, and returns.

- A task's stub is its return, `_EDFUserEnd`: the task ends as if it had finished.
- The stub of the code under the tasks is `EDFUserStub`, set by the platform.
- A fault with `mepc` inside a stub, or under the tasks with no `EDFUserStub` set, stops
  the core: to go on would loop.

`mtval` gives nothing more: the cause and `mepc` are what there is.

**A budget spent in U-mode ends the task.** On the budget bit of the slot on top, the
kernel sends that U-mode task to its stub. A task is charged only at its own level, so
the timer's interrupt comes in the task itself, or right after a system call it was
in. The budget hook is called all the same; the task ends whatever it returns. The
code under the tasks has no slot, so no budget.

**System calls.** A system call is `ecall` with its number in `a0`. It changes `a0`,
`t0` and `t1` and nothing else, and uses no stack.

| `a0` | Call | Does |
|---|---|---|
| 0 | end | ends the task; a fault outside a U-mode task |
| 1 | mask (`EDFUserMask`) | clears `mie.MEIE`; answers whether the interrupts were on |
| 2 | unmask (`EDFUserUnmask`) | sets `mie.MEIE` |
| 3 | pins (`EDFUserPins`) | with `a1` 0, answers SIO's GPIO_IN; else writes `a2` to the register of SIO at offset `a1`, one of GPIO_OUT's SET (0x18), CLR (0x20) and XOR (0x28) and GPIO_OE's SET (0x38) and CLR (0x40), and answers 0, or −1 for another offset |

The mask clears `mie.MEIE` alone: the timer's interrupt, which brings the budget's
end, still comes, so a masked section that faults or loops is still cut. `MPIE` and
`MEIE` are set again on every way to a stub. The time needs no call
([The core](#the-core), item 4), nor the overruns: U-mode reads the kernel's counters
in the kernel's data.

## Escapement Forth in U-mode

`make -C sw/forth` builds `build/forth.elf` with `forth_u.ld`, each source an object
of its own so that the Forth's data go to region 1.

| Part | Holds |
|---|---|
| the first 56 KiB | 27 KiB of code and constants, 0.5 KiB of the kernel's data, the stack's guard, the M-mode stack above it |
| the last 8 KiB, region 1 | a 4 KiB U-mode stack, 1.2 KiB of the Forth's globals and buffers |
| SDRAM | 93 KiB: the Forth's dictionary, code space, names and contexts |

With `SDRAM=words` or `far` ([sw/forth/README.md](../sw/forth/README.md#memory)) the
code space stays in the SRAM, 3,584 cells, 14 KiB, and region 1 is the last 32 KiB.
The
deepest the stack went, measured on the M-mode build's sessions: 816 bytes for the
console's, 1,016 with the I2C examples, 1,108 with the display's, a quarter of the
4 KiB.

- **Masking.** `ForthMask` and `ForthUnmask` are the system calls. The Forth's own
  `slots.c` masks around its bookkeeping, and the platform around its ring.
- **Memory.** `ForthMemory` lets the Forth read the SRAM but the stack's guard, and
  write only the part above the U-mode stack, so that a read of the guard or a write to
  the kernel's part gives a Forth error rather than a fault.
- **The pins.** The Forth's `output`, `high`, `low`, `toggle` and `pins` reach SIO
  through system call 3.
- **A fault in a slot.** The platform's hook stops the word of a slot that faulted
  through `SlotsRestarted`, as a restart of the core does on the Pico. That also
  forgets which words the slots below run: a restart then would stop none of them.
- **A fault at the console** has the kernel call the idle code again on an empty stack,
  the likeliest fault being a stack overflow; the console then runs `abort`, whose
  error empties the stacks and undoes a definition under way. The console prints the
  fault.
- **A word stuck in a slot.** Each slot's task has a kernel budget of half its period,
  under the Forth's own check at NEXT. A word of C stuck in a slot, which never
  reaches NEXT, is cut there: its task is ended before its deadline, and the
  platform's budget hook stops it as after a fault. The console says so.

## Cost

- **M-mode tasks** pay the test of `MPP` at the handler's entry and that of the U bit
  before the call: `LatencyEDFW` takes 26.0 cycles instead of 22.0 on `tb-edfw` when
  built with `EDF_UMODE` ([results.md](results.md#what-u-mode-costs-m-mode-tasks)).
  Built without it, nothing changes.
- **A U-mode task** was estimated, not measured, at about 10 cycles more than an
  M-mode one at its start (the CSRs and `mscratch` pushed, the stack swap) and about
  15 at its end (an `ecall` and the frame popped, no `mret`).
- **The SoC** with U-mode, and the cuts that came with it, takes 45,980 logic cells
  and reaches at least 21 MHz ([results.md](results.md#the-soc)).

## The four steps

U-mode was built in four steps, which comments in the code cite by number:

1. **The core:** KEEP, the `ecall` that pushes nothing, the overflow bit, the time
   readable from U-mode. Checked by `sw/edf/UmodeCheck.S`.
2. **The PMP:** regions 8 to 10 off under `ESCAPEMENT_FPGA`. Checked by
   `sw/edf/UpmpCheck.S`.
3. **The kernel:** U-mode tasks, the two stacks, faults and stubs, budgets, the
   system calls. Checked by `sw/edf/CheckUser.c`.
4. **The Forth:** the console and `SlotTask` in U-mode, the linker script,
   `ForthMemory` refusing the kernel's part. Checked by `tools/check_forth.py --faults`.

## How it is checked

[verification.md](verification.md#u-mode) describes the three images, the six mutants
of `tools/edf_mutants.sh` that break KEEP, the `ecall`, the overflow bit, Xh3irq's pop
and the opening of the time, and what the board adds: a debugger's single step across
a KEEP `mret` lands in the slot's task in U-mode, and a halt does not charge a task's
budget.

`tools/check_forth.py --faults`, on a build with `UEXTRA=-DCHECK_FAULTS`, which adds
the words `CRASH` and `HANG`, makes a fault at the console, a fault in a slot and a
slot's word stuck, and checks that the console goes on.

## Limits and open questions

- **The console has no budget.** At depth 0 a word stuck in a loop of C still holds
  the console, the slots going on. A Ctrl-C the kernel takes on the UART's interrupt
  would free it; it is not done.
- **One U-mode data region.** U-mode tasks other than the Forth's would each need
  their own data region, and there are none left.
- **The watchdog is within reach** of a deliberate `!`, through region 3.
- **Core 1 stays in M-mode:** the four PMP regions are all used.
