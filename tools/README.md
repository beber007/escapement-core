# Tools

The checkers and runners. Each has its full description, and for the checkers the
exact criteria, in the comment at its top.

All three platforms print an image's results in one format (`NAME: VALUE`, `dump
NAME INDEX VALUE`, `Results: ...`), so a checker reads the bench, the simulated SoC
or the board alike: pipe the output into it.

## Checkers of the scheduler

They read stdin and exit with a non-zero status on a failure. The command that
produces their input is at the top of the image's source in `sw/edf/`.

| Tool | Checks | Input from |
|---|---|---|
| `check_edf.py` | a schedule against EDF, replayed to the cycle: every start, end, release and deadline ([docs/verification.md](../docs/verification.md#the-schedule-against-edf)) | `CheckEDF`, `CheckTies`, `CheckTBS` and their variants |
| `check_margin.py` | no (m,k)-firm instance admitted ends past its deadline, with a tick of 10 cycles | `CheckMargin` |
| `check_overrun.py` | overruns as Escapement's hard kernel handles them | `CheckOverrun` and its variants |
| `check_budget.py` | the cycles counted per task, and the budget hook | `CheckBudget` and its variants; Escapement's `BudgetPico2`, with `--chained 16` when built without `WINDOWS=1` |
| `check_umode.py` | a U-mode test's `Results`: its marker, then no error | `UmodeCheck`, `CheckUser`, `UpmpCheck` |

For example:

```sh
sim/rp2350/tb-edf sw/edf/build/CheckEDF.elf --cycles 13000000 --dump CheckTasks 24 \
    --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
    --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
```

## Checkers of the SoC

| Tool | Checks | Options |
|---|---|---|
| `check_masking.py` | `soc_sim --masking` on masked sections of known length | `MaskCheck` |
| `check_forth.py [SOC_SIM [ELF]]` | a session typed at Escapement Forth's console on the simulated SoC, which it runs itself. Some ten minutes. | `--i2c`, `--accel`, `--display`: the Forth's I2C examples instead, twenty to forty minutes; `--events`: words run on an event, on a build of `MEXTRA=-DFORTH_EVENTS`, some five minutes; `--faults`: the faults of U-mode, on a build with `UEXTRA=-DCHECK_FAULTS`; `--pins`: the pins' words of `fpga/BOARD-CHECKS.md`, GPIO 10 held high; `--trace`: the events the web page's timeline reads; `--linked`: the pins sent to a page over Bluetooth |
| `check_uart.py [SOC_SIM]` | Escapement's two UART examples, its port built for the SoC, to the criteria of Escapement's own board check. It runs the simulation itself. | `--only echo`, `--only senders` |
| `check_gpio.py LOG` | the pins an image drove, from `soc_sim --gpio-log` | `--blink PIN:HIGH:LOW`, `--pulses PIN`, `--skip US`, `--tolerance FRACTION`, `--cycles-per-us N`, `--chip-mhz MHZ` |
| `check_litmus.py` | what Escapement's `LitmusPico2` left after running on both cores (stdin) | `--rounds N`, 1000 by default |
| `check_target.py ESCAPEMENT` | that the CSRs, the slots and the lines Escapement's target for this core is written for are this core's; `make -C sw/edf target` runs it | |
| `check_soak.py` | what `SoakEDF` left (stdin): no error, every task near its count of instances, the watchdog armed | `--seconds N`; `--reset timer`, `--reset force` for the two reset tests |

## Runners

| Tool | Does |
|---|---|
| `fpga_run.py ELF` | runs an image on the board through OpenOCD and prints its results as the bench does. `--seconds S`, `--symbol NAME`, `--dump NAME WORDS`, `--board BOARD` (ulx3s by default). The bitstream must be loaded first (`make -C fpga prog`). It prints the commits of this repository, Escapement and escapement-forth beside the results. |
| `sim_check.sh [PART...] [--mutants]` | runs the checks that need no board, but those [docs/verification.md](../docs/verification.md#the-layers) says are run by hand, against the pinned versions, and stops at the first that fails. Some 50 minutes on the Mac. `PART`, one of `bench`, `soc`, `memory` and `forth`, runs that part alone. |
| `xh3edf_replay.sh [DIR] [SETTLE]` | replays Escapement's scripts of its model of the unit on `hazard3_edf.v`, built without its deadline-monotonic priorities and with them, some 30 seconds for eleven scripts ([docs/verification.md](../docs/verification.md#escapements-model-of-the-unit)) |
| `edf_mutants.sh [NAME...]` | injects faults into the unit and the windows, one at a time, and reports each as caught or missed ([docs/verification.md](../docs/verification.md#mutants)). All of them by default; some ten minutes each. |
| `fmax.sh [SEED...]` | places and routes the core alone on an ECP5, without Xh3edf, with it, with windows, and with deadline-monotonic priorities besides (`VARIANTS=` names some of `base edf edfw edfwdm`, or `edfwmk`, with the (m,k)-firm slots too), and prints cells and maximum frequency ([docs/results.md](../docs/results.md#cost)). Needs `OSS_CAD`, the path of YosysHQ's OSS CAD Suite. |
| `profile.py ELF` | sums up by function a window that `sim/rp2350/tb --profile` printed ([sim/rp2350/README.md](../sim/rp2350/README.md#profiling)) |

## Helpers

| Tool | Does |
|---|---|
| `ci_inputs.sh JOB` | lists the files the CI's `bitstream` or `checks` reads; `--key` hashes them, so that the CI skips a job that already passed on them ([docs/verification.md](../docs/verification.md#the-layers)) |
| `listfiles` | expands a `.f` file list into source paths, for the Makefiles |
| `rom_vh.py BIN WORDS` | writes a binary as the case items of the SoC's ROM (`fpga/soc_rom.v`) |
| `mkflash.py ELF OUT` | makes a boot image of an image of the SoC, for the flash at 0x400000 ([fpga/README.md](../fpga/README.md#booting-from-the-flash)) |
| `soc_clock.py` | the SoC's clock for the Python tools: `SOC_KHZ` from the environment, else the default of `fpga/clock.mk` |
