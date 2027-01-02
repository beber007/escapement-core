# The RP2350 bench

One Hazard3 core, configured as on the RP2350, on a model of the chip's bus and of
the peripherals an Escapement image touches. It is simulated with CXXRTL, Yosys's
C++ backend, cycle for cycle.

The bench has two uses. It measures Escapement on the RP2350's core, calibrated
against a real Pico 2, which gives the figures to beat. And it runs the same core
with escapement-core's scheduler, to measure the difference and check the schedule.

- [Build](#build)
- [The benches](#the-benches)
- [Run](#run)
- [Options](#options)
- [Output](#output)
- [What is modelled](#what-is-modelled)
- [Calibration](#calibration)
- [Profiling](#profiling)
- [The Sloth floor](#the-sloth-floor)

## Build

You need Yosys with its CXXRTL backend (`yosys`, `yosys-config`), and a C++17
compiler.

```sh
make -C sim/rp2350            # tb, tb-edf and tb-edfw
make -C sim/rp2350 tb-edfw    # one of them
make -C sim/rp2350 tb-edfmk   # a fourth, for the (m,k)-firm tasks
```

Each bench is one large C++ file that Yosys generates from the Verilog; compiling it
takes several minutes.

## The benches

The same sources, `tb.v` and `tb.cpp`, built with different defines of
`config_rp2350.vh`:

| Bench | Core | Defines |
|---|---|---|
| `tb` | Hazard3 as on the RP2350 | |
| `tb-edf` | with Xh3edf, 8 slots, and its deadline-monotonic priorities | `ESCAPEMENT_EDF`, `ESCAPEMENT_DM` |
| `tb-edfw` | the same with 16 register windows, as the SoC's cores | `ESCAPEMENT_EDF`, `ESCAPEMENT_DM`, `ESCAPEMENT_WINDOWS` |
| `tb-edfmk` | the same with the (m,k)-firm slots ([docs/mk-firm.md](../../docs/mk-firm.md)), built on request alone | those of `tb-edfw` and `ESCAPEMENT_MK` |

`config_rp2350.vh` holds the values of the RP2350 datasheet, table 387. Two values
are the bench's, not the chip's: the reset vector, 0x20000000, since the bench starts
an image in SRAM where the chip runs its bootrom first; and `MTVEC_INIT`, which is
not in the table. With Xh3edf's registers left alone, `tb-edf` and `tb-edfw` run an
image exactly as `tb` does.

## Run

The bench takes an ELF image linked to start at 0x20000000, in SRAM.

Escapement's own images, built in its `Examples/pico2` with `ARCH=riscv`, run on
`tb`:

```sh
sim/rp2350/tb LatencyPico2.elf --instances 30
```

The images of `sw/edf/build/` ([sw/edf/README.md](../../sw/edf/README.md)) run on
`tb-edf`, or on `tb-edfw` for those built with windows, whose names end in `W`, `WL`
or are `UmodeCheck` and `CheckUser`. `CheckMargin` and those whose names begin with
`CheckMK` run on `tb-edfmk` alone:

```sh
sim/rp2350/tb-edfw sw/edf/build/LatencyEDFW.elf --instances 30
sim/rp2350/tb-edf sw/edf/build/CheckEDF.elf --cycles 13000000 --dump CheckTasks 24 \
    --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
    --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
```

The command for each check is at the top of its source in `sw/edf/`.

## Options

`tb ELF [options]`; `tb-edf` and `tb-edfw` take the same.

| Option | Does |
|---|---|
| `--instances N` | with an image that has `Results`, as the latency images, stop once it counts N instances (100 by default) |
| `--cycles N` | stop after N cycles (200,000,000 by default) |
| `--symbol NAME` | print the word at NAME, a symbol in SRAM, at the end |
| `--dump NAME WORDS` | print WORDS words from NAME, as `dump NAME INDEX VALUE` |
| `--no-contention` | the core's instruction and data ports never wait for each other on an SRAM bank |
| `--apb-waits READ WRITE` | the wait states of an APB read and write (2 and 3 by default) |
| `--trace-from CYCLE`, `--trace CYCLES` | print the bus transfers of those cycles to stderr |
| `--profile SYMBOL N` | print the PC in decode at each cycle of the Nth window from an alarm of TIMER0 to the decode of SYMBOL, as `profile CYCLE PC` |

## Output

On stdout, at the end:

```
4390912 cycles of clk_sys, 0 us of TIMER0
Results: Count 30, Sum 437, Min 21, Max 24, Last 21, mean 21.9 over the 20 after the first ten
```

- the cycles simulated, and TIMER0's time, which stays at 0 with the images of
  `sw/edf`: they use the scheduler's own time;

- `NAME: VALUE` for each `--symbol`, in decimal;
- `dump NAME INDEX VALUE` for each word of a `--dump`, in hexadecimal;
- a `Results:` line when the image has a symbol `Results`, five words: a count, a
  sum, a minimum, a maximum and the last value. The sum leaves out the first ten
  instances.

With an image that has `Results`, the bench exits with status 1 if it runs out of
cycles before the instances asked for. `fpga/build-sim/soc_sim` and
`tools/fpga_run.py` print the same format, so the checkers of `tools/` read any of
the three.

## What is modelled

`tb.v` brings the core's two AHB5 ports, instruction and data, out to `tb.cpp`. As
on the chip, each has its own port on the bus (RP2350 datasheet, 2.1). The debug
module is left out.

`tb.cpp` models, from the datasheet (release 9, built 2026-11-19):

- **The SRAM**, 520 KiB at 0x20000000, with zero wait states (2.1, 2.2.6), and the
  contention between the two ports: two managers of one priority take turns on an
  SRAM bank both reach in the same cycle (2.1.1), SRAM0-3 and SRAM4-7 being striped on
  the address's bits 3:2 (2.2.3).
- **SIO**, with zero wait states, and its RISCV_SOFTIRQ.
- **The APB peripherals**: an access takes at least three cycles to read and four to
  write (2.1.4). Each register has its aliases at +0x1000 (XOR), +0x2000 (set) and
  +0x3000 (clear) (2.1.3).
- **XOSC, CLOCKS, RESETS and PLL_SYS**, as far as an image's start-up reads them.
- **TICKS and TIMER0**: TIMER0 counts the ticks of its generator, which divides
  clk_ref (8.5, 12.8); its alarms 0 to 3 raise the IRQs 0 to 3 (3.2).

Every other peripheral register is plain storage, and each address of it is reported
once on stderr.

The simulated clock is clk_sys. Before an image moves clk_sys onto PLL_SYS it runs on
clk_ref, the 12 MHz crystal; after, at 150 MHz: clk_ref advances 12 cycles per 150.
The images of `sw/edf` leave the clocks alone; their time is the scheduler's own, 150
cycles a tick.

## Calibration

The bench was calibrated on five measurements of a Pico 2 and comes within 1.5
cycles of each. The table, and what the bus model had to include to get there, are
in [docs/results.md](../../docs/results.md#calibration-of-the-bench).

`--no-contention` and `--apb-waits 0 0` remove the RP2350's wait states. `tb-edfw
--no-contention` then gives the cycle counts of the SoC of `fpga/`, which has none.

## Profiling

`--profile` prints one line per cycle of a window that opens at an alarm of TIMER0
and closes when SYMBOL is decoded. `tools/profile.py` sums it up by function:

```sh
sim/rp2350/tb LatencyPico2.elf --profile LatencyTask 10 | tools/profile.py LatencyPico2.elf
```

It prints the functions in the order the core ran through them, with the cycles of
each stretch, then the cycles of each function over the window. It needs
`riscv64-elf-nm`. The profile of Escapement's path is in
[docs/results.md](../../docs/results.md#where-the-cycles-go-in-software).

## The Sloth floor

`sloth/` is an image with no kernel: a task that is the handler of TIMER0's alarm 0,
on the stock core. It measures what "tasks as interrupts" gives on hardware as it
is, before any change to the core. Built and run from `sim/rp2350/sloth/`:

```sh
riscv64-elf-gcc -march=rv32imac_zicsr_zifencei -mabi=ilp32 -mstrict-align -O2 \
    -ffreestanding -nostdlib -T sloth.ld sloth.S sloth.c -o sloth.elf
../tb sloth.elf --instances 30
```

It measures 37.7 cycles, 36 to 39, against 480.9 for Escapement's `LatencyPico2`.
