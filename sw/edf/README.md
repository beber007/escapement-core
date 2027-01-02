# The test kernel over Xh3edf

A small kernel for the core's scheduler, and the images that measure and check it. To
write an application, take Escapement's own kernel on this core, still experimental,
which has the hard kernel's API, or the soft one's with `FIRM=1`, under EDF or
deadline-monotonic priorities ([below](#escapements-own-port);
[docs/edf.md](../../docs/edf.md#the-kernel) says which options exclude others). This one
stays, to test the unit, and with what that kernel does not take: strict ties and
event-driven tasks in U-mode.
[docs/edf.md](../../docs/edf.md) explains the design and
[docs/xh3edf.md](../../docs/xh3edf.md) the registers; this page is how to build it and
use it.

- [Files](#files)
- [Build](#build)
- [The API](#the-api)
- [Build options](#build-options)
- [The images](#the-images)
- [Escapement's own port](#escapements-own-port)

## Files

| File | |
|---|---|
| `kernel.h` | the API: periodic tasks, created as by Escapement's hard kernel, event-driven tasks and budgets |
| `edf.h` | the unit's CSR numbers, the configuration, and the U-mode API |
| `edf.c` | the kernel: creating tasks, starting the time, the overrun and budget handler |
| `edf_a.S` | an image's entry, the vector table, the handler of the scheduler's interrupt, the U-mode entry and system calls |
| `edf.ld` | the linker script: an image in SRAM at 0x20000000 |
| `target.h` | what `CheckEDF.c` and `CheckOverrun.c` need to run over Escapement's kernel (`make checks`, `make firm-checks`) |
| `uart.h`, `watchdog.h` | the SoC's UART and watchdog, for the images that use them |
| `Check*.c`, `Latency*.c`, `Soak*.c`, `*.S` | the images, below |

## Build

You need `riscv64-elf-gcc` and a checkout of
[Escapement](https://github.com/beber007/escapement) at the commit `../deps.mk` names:
`LatencyEDF.elf` is Escapement's `LatencyPico2.c`, unchanged, built
against this kernel. The `Escapement.h` it includes is a line the Makefile writes into
the build's folder, which includes `kernel.h`.

```sh
make -C sw/edf                     # for the bench, into build/
make -C sw/edf fpga                # for the SoC, into build-fpga/
make -C sw/edf port                # Escapement's own port for the SoC, into build-port/
make -C sw/edf target              # its target for this core, into build-port-xh3edf/
make -C sw/edf checks              # the checks below over that target, into build-checks/
make -C sw/edf firm-checks         # CheckMK over its FIRM=1, for tb-edfw and the SoC
make -C sw/edf ESCAPEMENT=<dir>    # another checkout than ~/projects/escapement
make -C sw/edf STRICT=1            # stop if the checkout is not at the pinned commit
```

Without `STRICT=1` a checkout at another commit, or with changes, gives a warning
and the build goes on.

The images for the SoC differ in two ways: the stack starts at the top of 64 KiB of
SRAM, not 520, and the tick and the clock come from `fpga/clock.mk`.

## The API

`kernel.h` documents each call. In short:

| Call | |
|---|---|
| `OSCreateTask(task, periodCycles, periodOffset, deadline, argument)` | a periodic task, as Escapement's hard kernel takes it; the period, `periodCycles * 2^30 + periodOffset` ticks, must stay below 2^31 |
| `OSCreateEventTask(task, workLoad, argument)` | an event-driven task under the total bandwidth server; returns its slot, or -1 |
| `OSCreateFirmTask(...)`, `OSSetExecution(slot, wcet)`, `OSSetAperiodicUtilization(...)` | with `EDF_MK`, the (m,k)-firm tasks and what their admission test counts |
| `OSReleaseTask(slot)` | releases an event-driven task; one CSR write, callable from a task or an interrupt handler |
| `OSEndTask()` | ends the instance; it is the task's `return` and must be its last statement |
| `OSStartMultitasking(f, argument)` | starts the time, the first instances arriving together `EDF_START_LEAD` ticks on (20), and runs the idle loop, `_OSIdleHook` if set |
| `OSInitializeSystemClocks()` | nothing here; kept so that `LatencyPico2.c` builds |
| `OSSetOverrunHook(hook)`, `OSGetOverruns()`, `OSGetTaskOverruns()` | overruns, as in Escapement's hard kernel |
| `OSSetBudget(slot, ticks)`, `OSSetBudgetHook(hook)`, `OSGetBudgetOverruns()` | budgets, which Escapement's `EscapementHard.c` does not have |
| `OSGetMaxCycles(slot)`, `OSGetTaskCycles(slot)`, `OSGetCycles()` | the cycles the unit counted for a task |
| `OSSetDeviceHandler(line, handler)` | with `EDF_DEVICES`, a device's interrupt line, below 64, enabled at priority 15 with a short handler in M-mode, which releases an event-driven task |

Slots are numbered from 0 in the order of creation, periodic and event-driven alike.
The kernel has 8 (`EDF_SLOTS` in `edf.h`, which must match the core's) and frees
none.

A minimal image:

```c
#include "kernel.h"

static void Blink(void *argument)
{
  /* the work of one instance */
  OSEndTask();
}

int main(void)
{
  OSInitializeSystemClocks();
  OSCreateTask(Blink, 0, 1000, 1000, NULL);   /* every 1000 ticks, deadline 1000 */
  return OSStartMultitasking(NULL, NULL);
}
```

Not implemented: Escapement's power-aware kernel, event
descriptors, live tasks, the second core, the FIFO queues and
buffers. Escapement's kernel on this core has the last five.

### U-mode

With `EDF_UMODE`, declared in `edf.h` ([docs/umode.md](../../docs/umode.md)):

| | |
|---|---|
| `EDF_USER_TASK(task)` | marks a task given to `OSCreateTask` or `OSCreateEventTask` as running in U-mode |
| `EDFSetUserStack(top)` | the top of the U-mode stack, set before `OSStartMultitasking` |
| `EDFEnterUser(entry, argument)` | the code under the tasks goes on in U-mode, in `entry`, and never comes back |
| `EDFUserStub` | where the code under the tasks goes after a fault, in U-mode |
| `EDFUserFaultHook`, `EDFUserFault` | a hook called at each fault from U-mode, and the record of the last one: count, cause, PC, `EDFDONE` |
| `EDFUserMask()`, `EDFUserUnmask()` | system calls 1 and 2: hold the external interrupts, and let them in again |
| `EDFUserPins(reg, value)` | system call 3: read SIO's GPIO_IN, or write one of its set, clear and XOR registers |

The kernel does not set the PMP: the image does, as `UpmpCheck.S` does.

## Build options

Passed with `-D` on the compiler's command line; the Makefile sets them per image,
and `EXTRA=` adds more.

| Define | Effect |
|---|---|
| `EDF_WINDOWS` | the handler for a core with register windows, and `MWINDOWS` enabled; run on `tb-edfw` or the SoC |
| `EDF_LEAD=n` | early release, n ticks before each arrival (1 to 65535) |
| `EDF_TIES_STRICT` | a task of equal deadline does not preempt |
| `EDF_DM` | deadline-monotonic priorities; `OSStartMultitasking` returns FALSE on a core without them |
| `EDF_MK` | (m,k)-firm tasks, for a core with them; not with `EDF_LEAD` |
| `EDF_TIME0=n` | the time at the start, 0 by default |
| `EDF_UMODE` | U-mode tasks; needs `EDF_WINDOWS` |
| `EDF_DEVICES` | the handler takes devices' lines too (`OSSetDeviceHandler`); three instructions more before each claim |
| `EDF_TICK_CYCLES=n` | the cycles of a tick, 150 by default; the `fpga` target takes it from `fpga/clock.mk` |
| `SOC_KHZ=n` | the SoC's clock, for the images that compute a baud rate or a time |
| `RV=prefix` | the RISC-V toolchain's prefix, `riscv64-elf-` by default (sw/forth and fpga take it too) |

## The images

`make` builds those marked bench or `tb-edfw`; `make fpga` builds them all for the SoC,
`FlashWrite` only with `FLASH_IMAGE=`. The command that runs and checks each one is at
the top of its source. A name ending in `W` is built with `EDF_WINDOWS`, in `WL` with
`EDF_LEAD=1` too, in `L` with `EDF_LEAD=1` alone.

| Image | Source | For | What it does | Checked by |
|---|---|---|---|---|
| `LatencyEDF`, `LatencyEDFW` | Escapement's `LatencyPico2.c` | bench, SoC | the cycles from the idle loop's last stamp to a task's first instruction | the `Results:` line |
| `LatencyTick`, `LatencyTickW`, `LatencyTickWL` | `LatencyTick.c` | bench, SoC | the same, timed from the arrival's tick by the unit's own clock | the `Results:` line |
| `CheckEDF`, `CheckEDFW`, `CheckEDFWL` | `CheckEDF.c` | bench, SoC | six periodic tasks at density 0.99 and an event-driven one, with a trace of every start, end and release | `tools/check_edf.py` |
| `CheckTies`, `CheckTiesStrict` | `CheckEDF.c`, `CHECK_TIES` | bench, SoC | two tasks whose deadlines fall equal, under each tie rule | `tools/check_edf.py` |
| `CheckTBS`, `CheckTBSWL` | `CheckEDF.c`, `CHECK_TBS` | bench, SoC | two event-driven tasks sharing the server | `tools/check_edf.py` |
| `CheckDM`, `CheckDML`, `CheckDMW`, `CheckDMWL` | `CheckEDF.c`, `CHECK_DM` and `EDF_DM` | bench, SoC | seven tasks under deadline-monotonic priorities, two of them of the same deadline | `tools/check_edf.py` |
| `CheckMK`, `CheckMKW`, `CheckMKDMW`, `CheckMKQuiet`, `CheckMKFull`, `CheckMKLater`, `CheckMKOrder` | `CheckEDF.c`, `CHECK_MK` and `EDF_MK` | `tb-edfw`, SoC | (m,k)-firm tasks beside mandatory and event-driven ones, in four sets | `tools/check_edf.py` |
| `CheckMargin` | `CheckMargin.c`, `EDF_MK`, a tick of 10 cycles | `tb-edfw` | a (1,2)-firm task that declares a longer execution at each optional instance, up to its deadline, and a task that preempts it | `tools/check_margin.py` |
| `CheckOverrun`, `CheckOverrunW`, `CheckOverrunStop` | `CheckOverrun.c` | bench, SoC | a task that overruns twice; the hook going on, or stopping the system | `tools/check_overrun.py` |
| `CheckBudget`, `CheckBudgetW`, `CheckBudgetWL` | `CheckBudget.c` | bench, SoC | the cycles counted across preemptions, and tasks past their budgets | `tools/check_budget.py` |
| `UmodeCheck` | `UmodeCheck.S` | `tb-edfw`, SoC | the core's side of U-mode: KEEP, the `ecall`, the overflow bit, Xh3irq's context | `tools/check_umode.py` |
| `CheckUser` | `CheckUser.c` | `tb-edfw` | U-mode tasks: stacks, faults contained, system calls, a budget cutting a task | `tools/check_umode.py` |
| `UpmpCheck` | `UpmpCheck.S` | SoC | what U-mode may and may not reach with the PMP set as the Forth's was until 2026-12-17, the SRAM in two halves | `tools/check_umode.py` |
| `MaskCheck` | `MaskCheck.S` | simulated SoC | three masked sections of known length, an interrupt pending in two; one held back by its bit of `mie`, two sources off one within the other, and an interrupt taken three times at one place, for `soc_sim --masking` | `tools/check_masking.py` |
| `PmpCheck` | `PmpCheck.c` | SoC | the PMP's refusals in M-mode, as Escapement's stack guard uses them | its `Results` |
| `DeviceTask`, `DeviceTaskW` | `DeviceTask.c` | SoC | a pin's edge whose handler releases an event-driven task, which runs before the task that raised the pin goes on | its `Results` |
| `GpioCheck`, `PwmCheck`, `SpiCheck` | `GpioCheck.c`, `PwmCheck.c`, `SpiCheck.c` | SoC | the pins' interrupts, the PWM and SPI0, without the kernel | its `Results` |
| `MemCheck`, `MemAll` | `MemCheck.c` | SoC | the flash and the SDRAM; `MemAll` every word of the SDRAM | its `Results` |
| `MemDual` | `MemDual.c` | SoC | the SDRAM and its cache under both cores at once: evictions of each other's lines, both writing the same lines | its `Results` |
| `FlashWrite` | `FlashWrite.c` | SoC | writes a boot image into the flash (`FLASH_IMAGE=`) | its symbols |
| `UartEcho` | `UartEcho.c` | SoC | a greeting, then each byte received sent back in capitals | by eye, or `soc_sim --input` |
| `I2cCheck` | `I2cCheck.c` | SoC | scans both buses, reads the SHT4x and the ADXL345, prints a line a second | by eye |
| `SoakEDF` | `SoakEDF.c` | SoC | the endurance test, with the watchdog; a second of 1 s | `tools/check_soak.py` |
| `SoakEDFSim`, `SoakEDFHang`, `SoakEDFForce` | `SoakEDF.c` | simulated SoC | the same with a second of 4,000 ticks; a task that hangs; a reset through TRIGGER | `tools/check_soak.py` |

## Escapement's own port

`make -C sw/edf port` does not build this kernel. It runs Escapement's own Makefile
for its RP2350 RISC-V port, with a linker script cut to the SoC's 64 KiB, and puts
Escapement's examples in `build-port/`. `PORT_KERNEL=SOFT` builds its soft kernel
instead, into `build-port-soft/`. These images schedule in software and run on the
simulated SoC and the board
([fpga/README.md](../../fpga/README.md#escapements-port)).

`make -C sw/edf target` builds the same examples on Escapement's target for this core,
its `KERNEL=XH3EDF`, into `build-port-xh3edf/`: Escapement's API, the scheduling left to
Xh3edf. It first runs `tools/check_target.py`, which fails if the CSRs, the slots or the
lines that target is written for are not this core's.

`make -C sw/edf checks` builds the checks of this kernel over that one, for the SoC,
into `build-checks/`: `CheckEDF`, `CheckTBS`, `CheckTies`, `CheckOverrun` and
`CheckOverrunStop`, from the same sources (`target.h`), read by the same checkers. A
name ending in `W` has the windows. An event-driven task is released through its event
there, and the first instances arrive at tick 0. `CheckBudget` and `CheckUser` have
their counterparts in Escapement's examples, `BudgetPico2` and `UserPico2`. Strict ties,
which that kernel does not take, and the early release (`EDF_LEAD`; `LEAD=1` there) are
checked over this one alone, and so is `EDF_DEVICES`: that kernel serves a device's line
in its own way, by `OSSetISRDescriptor`.

`make -C sw/edf firm-checks` builds the images whose names begin with `CheckMK`, but
`CheckMKQuiet`, over that kernel with `FIRM=1`, into `build-checks/` too. They run as
those of this kernel do, with `--symbol LateReleases` besides
([docs/verification.md](../../docs/verification.md#the-schedule-against-edf)).

An application for that kernel is built as Escapement's examples are, with the linker
script this Makefile writes; Escapement's `docs/api.md`, "On escapement-core's Hazard3",
tells what it takes there. `sw/forth` is one, with linker scripts of its own.
