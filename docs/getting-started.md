# Getting started

This tutorial takes you from a fresh clone to four results, all in simulation; no
board is needed:

1. the latency of the scheduler in the core, about 22 cycles;
2. the same test on the RP2350's own core, with Escapement's kernel scheduling in
   software, about 480 cycles;
3. a schedule checked against earliest deadline first, cycle by cycle;
4. the two-core SoC simulated, with a Forth console on it.

Allow about an hour, mostly for compiling: each simulator is one large C++ file.

## 1. What you need

| Tool | For | Version used here |
|---|---|---|
| [Yosys](https://github.com/YosysHQ/yosys) with its CXXRTL backend, on the `PATH` | turning the Verilog into a C++ simulator | 0.71 |
| a C++17 compiler | compiling the simulators | |
| `riscv64-elf-gcc` | the images | |
| Python 3 | the checkers | |
| GNU Make, git | | |

On macOS with Homebrew:

```sh
brew install yosys riscv64-elf-gcc
```

On Linux, the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)
provides Yosys; put its `bin` on the `PATH`. The Makefiles call the compiler
`riscv64-elf-gcc`; for a toolchain with another prefix, give it as `RV`, for example
`make RV=riscv64-unknown-elf-` (and `NM=riscv64-unknown-elf-nm` for the tools in
`tools/`). It must be able to build for RV32 with Zba, Zbb, Zbs, Zca and Zcb
(`-march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32`); GCC 16.2 builds them.

Check:

```sh
yosys-config --datdir
riscv64-elf-gcc --version
```

## 2. Get the sources

Two of the images are built from Escapement's own latency test, so you need a
checkout of Escapement at the commit `sw/deps.mk` pins. The Makefiles look for it in
`~/projects/escapement`.

```sh
git clone https://github.com/beber007/escapement-core
git clone https://github.com/beber007/escapement ~/projects/escapement
cd escapement-core
git -C ~/projects/escapement checkout $(sed -n 's/^ESCAPEMENT_REF *?= *//p' sw/deps.mk)
```

If your checkout is elsewhere, add `ESCAPEMENT=<dir>` to each `make -C sw/edf`
below. If it is at another commit, the build prints a warning and continues.

All the commands below run from the root of escapement-core.

## 3. Measure the scheduler in the core

Build the bench for the core with the scheduler and register windows, then the
images:

```sh
make -C sim/rp2350 tb-edfw
make -C sw/edf
```

The first command takes several minutes. Then run Escapement's latency test,
`LatencyPico2.c`, built unchanged against the `sw/edf` kernel:

```sh
sim/rp2350/tb-edfw sw/edf/build/LatencyEDFW.elf --instances 30
```

After about three minutes it prints:

```
4390912 cycles of clk_sys, 0 us of TIMER0
Results: Count 30, Sum 437, Min 21, Max 24, Last 21, mean 21.9 over the 20 after the first ten
```

A periodic task arrives every 1,000 ticks. Each number counts the cycles from the
idle loop's last timestamp before the arrival to the task's first instruction: about
22. As in Escapement's test, the first ten instances are left out of the mean. With
the default of 100 instances, the mean is 22.0.

In those 22 cycles, the unit in the core released the task, saw that it had the
earliest deadline and raised an interrupt; the core switched to a fresh register
window; and a short handler claimed the task and called it.
[architecture.md](architecture.md#from-an-arrival-to-a-task) has the steps.

## 4. Compare with the kernel in software

For comparison, run the same test on the unmodified RP2350 core under Escapement's
own kernel. This needs the bench of the stock core and Escapement's RISC-V build of
its examples:

```sh
make -C sim/rp2350 tb
make -C ~/projects/escapement/Escapement/CORTEX-Mx/RP2350/Examples/pico2 ARCH=riscv
sim/rp2350/tb ~/projects/escapement/Escapement/CORTEX-Mx/RP2350/Examples/pico2/build-riscv/LatencyPico2.elf --instances 30
```

The mean is about 480 cycles. A real Pico 2 measures 474 on the same test; on its
calibration runs the bench comes within 1.5 cycles of the chip ([results.md](results.md#calibration-of-the-bench)).

## 5. Check a schedule

A low latency says nothing about whether the scheduler picks the right task.
`CheckEDFW` runs six periodic tasks at a density of 0.99 plus one event-driven task,
and logs every start, end and release with its cycle. `tools/check_edf.py` replays
that trace against EDF:

```sh
sim/rp2350/tb-edfw sw/edf/build/CheckEDFW.elf --cycles 13000000 --dump CheckTasks 24 \
    --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
    --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
```

The run takes about ten minutes, then the checker prints:

```
3412 events over ticks 20 to 86651, 993 starts, 7 tasks; the longest start after due, 53 cycles
event-driven releases: 217 at once, 217 waited, 217 kept, 0 lost; the server's last deadline 86851
ok: every start, preemption, end and deadline as EDF orders them, ties preempt, as in Escapement
```

It reports an error, and exits with a non-zero status, for any start EDF would not
have made, any missed deadline, and any register changed across a preemption.
[verification.md](verification.md) describes what it checks, and how the checker
itself is tested with injected faults.

## 6. Run the SoC

The bench is a single core on a model of the RP2350's bus. `fpga/` holds a complete
SoC, with two cores and peripherals at the RP2350's addresses, and it can be simulated
too:

```sh
make -C fpga sim
make -C sw/edf fpga
fpga/build-sim/soc_sim sw/edf/build-fpga/LatencyEDFW.elf --instances 30
```

The mean is 23.0 cycles, identical for every instance: the SoC's bus has no wait
states, so nothing varies. A ULX3S board gives the same figure
([results.md](results.md#on-the-board)).

The simulated SoC runs about 32,000 cycles per second, so the 30 instances (4.5
million cycles) take a few minutes.

## 7. Talk to it

Escapement Forth runs on the SoC, its words in U-mode behind the PMP. You need a
checkout of [escapement-forth](https://github.com/beber007/escapement-forth) at the
commit `sw/deps.mk` names:

```sh
git clone https://github.com/beber007/escapement-forth ~/projects/escapement-forth
git -C ~/projects/escapement-forth checkout 584c500ca21162a6683a0145c6726f269030ac8b
make -C sw/forth
fpga/build-sim/soc_sim sw/forth/build/forth.elf --console --cycles 4000000000
```

What you type goes to the SoC's UART; Ctrl-] quits. The simulation is several
hundred times slower than the board, so each line takes a few seconds to answer. Try:

```
1 2 + .
```

`tools/check_forth.py` types a longer session and checks the replies, in about ten
minutes.

## Where next

- [edf.md](edf.md) explains why a task can be an interrupt handler, and how the unit
  works.
- [xh3edf.md](xh3edf.md) is the reference of its registers.
- [sw/edf/README.md](../sw/edf/README.md) shows how to write a task set of your own
  on the test kernel, and which kernel to take for an application.
- [fpga/README.md](../fpga/README.md) builds the SoC for a ULX3S board, and
  [fpga/BOARD-CHECKS.md](../fpga/BOARD-CHECKS.md) checks it step by step.
- [results.md](results.md) has every figure and how it was measured.
