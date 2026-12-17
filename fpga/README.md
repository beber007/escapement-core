# The core on an FPGA

A small SoC to run the images of `sw/edf` on an ECP5 board and count their cycles
there, a ULX3S 85F. It first ran on one on 2026-12-16 ("On the board", below), and
gave the simulation's cycle counts.

## What is in it

- `soc.v`: two cores, each configured as `sim/rp2350`'s `tb-edfw` (Xh3edf and 16
  register windows), with Hazard3's debug module for both, reached through the ECP5's
  own JTAG port. Core 0 starts at 0x20000000; core 1 in its ROM, held in reset while
  the PSM's FRCE_OFF says so. Each core's `h3.unblock` wakes both.
- `soc_rom.v` and `core1_rom.S`: core 1's ROM at 0, on its instruction port. It does
  what the RP2350's bootrom does on core 1: it waits for core 0's launch sequence
  through the SIO FIFOs, then sets `mtvec` and `sp` and jumps to the entry point
  core 0 gave. `make -C fpga rom` assembles it into `core1_rom.vh`, kept in the
  repository so that the bitstream needs no RISC-V toolchain. Core 1's parameters are
  Hazard3's own, but for its reset vector: the Makefile copies
  `hazard3_config_inst.vh` and checks that the copy differs on that line alone.
- `soc_sram.v`: 64 KiB at 0x20000000 with four ports, the two cores' instruction and
  data ports, and no wait states on reads. The words are striped four ways, as the
  RP2350's banks, and each stripe has a copy for each port to read. A write lands in
  all four copies of its stripe; when both cores write the same stripe in the same
  cycle, one of them waits a cycle, each in turn. A read sees a write that lands in its
  own cycle. The RP2350 has wait states on its bus; the board
  does not.
- `soc_arbiter.v`: the peripherals' bus, shared by the two cores. When both reach a
  peripheral in the same cycle, core 1 waits a cycle; the one held then goes out before
  any new one, so core 0 may wait a cycle after it. SIO has a port for each core
  instead. Core 1 is reset a cycle after it is asked to be, starting no transfer in
  that cycle: a write in its data phase completes, one still waiting for the SRAM or
  the arbiter is dropped. An address no peripheral answers gets AHB's error, so a load
  or a store there faults (cause 5 or 7) instead of reading 0 or vanishing; the SRAM
  and SIO still answer at their mirrors. The peripherals act on a data phase only
  once HREADY ends it, ready for a master or a slave that waits; the SRAM's read
  registers do not yet, which a DMA would need.
- `soc_monitor.v`: the SRAM's global exclusive monitor, as the RP2350's bus has one, for
  `lr.w`, `sc.w` and the AMOs between the cores. Hazard3 keeps only a local monitor,
  and takes from the bus whether an exclusive access held. An `sc.w` holds only if no
  write of the other core reached its 8-byte granule since the `lr.w`; one that fails
  does not write. An exclusive access or an AMO anywhere but the SRAM faults.
- `soc_uart.v`: UART0 of the RP2350 at 0x40070000, an Arm PL011 with its registers,
  FIFOs and interrupts, on line 33 of core 0, as much of it as Escapement's driver and a
  polled console use; it leaves reset set for 115,200 baud at 12.5 MHz, so that the
  console works unset. Its receive FIFO keeps 256 bytes, not 32, as the board's serial
  link has no flow control. What it leaves out is in its header; `sw/edf/uart.h` polls
  it.
- `soc_i2c.v`: two I2C controllers, I2C0 at 0x40090000 and I2C1 at 0x40098000, with
  the registers of the RP2350's, so that Escapement Forth's I2C examples run here as
  they are. A master of 7-bit addresses; software polls it. Its SCL counts are in
  cycles of the RP2350's 150 MHz, whatever the SoC's clock, so the counts of a Pico 2
  give the same 100 kHz.
- `soc_chip.v`: the other registers of the RP2350 the examples reach: its chip id,
  RESETS, which holds the I2C controllers in reset as the RP2350 does, and IO_BANK0 and
  PADS_BANK0, which do nothing here. For Escapement's port, CLOCKS, XOSC and PLL_SYS,
  which say ready at once and change nothing: the SoC has one clock. Of the PSM, the
  PROC1 bit of FRCE_OFF, which holds core 1 in reset.
- `soc_timer.v`: the RP2350's TIMER0 at 0x400B0000, its four alarms on the IRQs 0 to
  3, with its microsecond from TICKS, as Escapement's port uses it.
- `soc_sio.v`: of the RP2350's SIO at 0xD0000000, what Escapement's port reaches, a
  port for each core: CPUID, GPIO_IN, GPIO_OUT and GPIO_OE, the two FIFOs between the
  cores, 4 words each, and RISCV_SOFTIRQ on each core's soft interrupt. GPIO_IN reads
  the board's inputs ORed with the pins driven, two cycles late, undebounced.
- `soc_watchdog.v`: the RP2350's watchdog at 0x400D8000, with its microsecond from the
  TICKS block at 0x40108000, so that it is armed as on a Pico 2 (see below).
- `top.v`: the board's 25 MHz oscillator through a PLL to the SoC's clock, 18.75 MHz
  (`clock.mk`), a reset, and an LED that blinks once the PLL locks. GPIO 25, 2, 3 and 4,
  those Escapement's examples drive, light leds 1 to 4 and come out on gp[2] to gp[5] of
  the header J1. The buttons FIRE1, FIRE2, UP, DOWN, LEFT and RIGHT are GPIO 10 to 15,
  high when pressed.
- `soc_sim.cpp`: the same SoC simulated by CXXRTL, the debug module idle, the UART's
  lines those of a terminal, and on each I2C bus the devices of Escapement Forth's
  bench, a SHT4x at $44, an ADXL345 at $53 and a display at $3C, answering at the level
  of the lines.
- `ulx3s/`: the board's pins (`ulx3s.lpf`, from emard/ulx3s's `ulx3s_v20.lpf`), its
  OpenOCD configuration through the FT231X of its USB port (`ulx3s.cfg`), and its
  FPGA, an LFE5U-85F (`board.mk`). OpenOCD sees the two cores as two targets; core
  0's is the one `tools/fpga_run.py` loads and resumes. Another board would be another
  such directory.

The register file has no reset here (`ESCAPEMENT_FPGA`), so it fits in block RAM.

## Build and run

`BOARD-CHECKS.md` lists what to run first on the board, and what to expect.

The tools come from the OSS CAD Suite; the Makefile looks for it in
`~/opt/oss-cad-suite-20261212`, or in `OSS_CAD`. `BOARD` defaults to `ulx3s`.

```sh
make -C sw/edf fpga                      # the images, with the stack at the top of 64 KiB
make -C fpga                             # fpga/build-ulx3s/top.bit
make -C fpga prog                        # load it into the FPGA (lost at power off)
tools/fpga_run.py sw/edf/build-fpga/LatencyEDFW.elf
```

`tools/fpga_run.py` loads an image through OpenOCD, runs it, halts the core and
prints its results as the simulator does, so `tools/check_edf.py` reads them too. Its
docstring gives the command for `CheckEDFW`.

To run the same image on the simulated SoC:

```sh
make -C fpga sim
fpga/build-sim/soc_sim sw/edf/build-fpga/LatencyEDFW.elf
```

The blocks the two cores share have benches of their own in `test/`, under Icarus
Verilog: random traffic from both cores against a model, each read checked. `tb_monitor`
has the cores increment shared counters with `lr.w` and `sc.w`, and each counter must
end equal to the `sc.w` that held on it. `tb_live1` resets core 1 while its write waits
in the SRAM or the arbiter, and checks that it does not land. `make -C fpga test` runs
the five, `tb_uart` the UART looped on itself, its bit time, FIFOs and interrupts, and
`tb_ticks` the microsecond (below, "The clock"). A write through the SRAM's mirror,
64 KiB above, must clear a reservation of the address below it: `tb_monitor` has core
1 reach the counters that way.

## The clock

`clock.mk` sets the SoC's clock, `SOC_KHZ`, 18,750 by default since 2026-12-16 (12,500
before), and the kernel's tick, `TICK_US`, 8 us, 150 cycles as on the RP2350; the
Makefiles of `fpga`, `sw/edf` and `sw/forth` include it, and the tools read it
(`tools/soc_clock.py`). From it come the PLL, which `ecppll` generates into `build-gen/`
and must reach exactly from 25 MHz, TIMER0's and the watchdog's microsecond, the UART's
divisor at reset for 115,200 baud, the I2C's weight of a cycle (150 MHz over the clock,
so the clock must divide 150 MHz), the kernel's `EDF_TICK_CYCLES` and the Forth's time.
Set on make's command line, the same for each:

```sh
make -C fpga SOC_KHZ=12500 TICK_US=10      # the first board runs' clock
make -C sw/edf -B fpga SOC_KHZ=12500 TICK_US=10   # -B: the images do not follow it
```

Escapement's port sets its UART for 115,200 baud from a 12 MHz clock: at another clock
its line runs at 115,200 times the clock over 12 MHz, 180,000 baud at 18.75 MHz.

On 2026-12-16 the simulation ran at 18.75 MHz, everything built that way: the UART's
echo, the I2C on both buses, the Forth's console, a hung task reset by the watchdog,
`LatencyEDFW` at 23 cycles. It found a fault at once: TIMER0 counted 18 cycles to the
microsecond, not 18.75, because the sum of `soc_ticks.v`'s thousandths overflowed 10
bits, which 12.5 MHz never reaches. `test/tb_ticks.v` now runs `soc_ticks` at five
clocks, 1,000 of its microseconds to take exactly `SOC_KHZ` cycles.

## The console

On the board the UART goes through the FT231X of the USB port, the one OpenOCD uses
for JTAG: load the image and let OpenOCD quit. The chip then stays in OpenOCD's
bit-bang mode, and the port echoes each byte with bits 0, 1 and 3 set:
`$OSS_CAD/bin/openFPGALoader -b ulx3s --detect` puts it back to serial without
stopping the core (2026-12-16). Then open the serial port at 115,200 baud.
In the simulation, `--input FILE` types a file and `--console` the keys, the terminal
raw (Ctrl-] ends):

```sh
make -C sw/edf fpga
fpga/build-sim/soc_sim sw/edf/build-fpga/UartEcho.elf --console
```

`sw/forth` builds Escapement Forth for the SoC, and `tools/check_forth.py` checks it
there. The simulation runs some 32,000 cycles a second, about 400 times slower than the
board: a millisecond takes a third of a second.

Its words run in U-mode (docs/umode.md): the PMP keeps them off the kernel, a word that
faults is stopped there, and so is a word of C stuck in a slot, at the kernel's budget.
`make -C sw/forth machine` builds it all in M-mode instead, as before
(`build-m/forth.elf`). `tools/check_forth.py --faults`, on a build with
`UEXTRA=-DCHECK_FAULTS`, checks a fault at the console, one in a slot and a slot's word
stuck. The SoC's PMP reads R from bit 2 of a region's
configuration and X from bit 0, as the RP2350's does (its erratum E6).

## The I2C buses

On the ULX3S, I2C0 is on gp[0] (SDA) and gn[0] (SCL) of the header J1, I2C1 on gp[1]
and gn[1], with 3.3 V and GND beside them, for a Grove I2C hub. The FPGA pulls the lines
up weakly; the hub's own pull-ups are what make 100 kHz work.

`sw/edf/I2cCheck.elf` scans both buses and reads the SHT4x and the ADXL345 from C, and
`tools/check_forth.py --i2c` types `i2c.fs` and `sht4x.fs`, unchanged, at the Forth's
console. Both pass in the simulation, and `adxl345.fs` does too, typed after
`i2c.fs`: 0, 0 and 998 mg, the device flat.

`hub.fs` serves both sensors and the display on one bus. When it ran its word every
millisecond on an RP2350, every run here went over the trial's budget of a tenth of the
period, 100 us, and was cut. Since escapement-forth's pull request #64 it runs it every
10 ms on every chip. With `oled.fs` the display is then written, but a run took up to
1,011 us, and 36 of 479 went over the budget of 1 ms and were cut (soc_sim,
2026-12-14). The clock, 12.5 MHz, is twelve times slower than a Pico 2's.

## The watchdog

`soc_watchdog.v` has the RP2350's registers: CTRL with ENABLE, TRIGGER, the pauses and
the time left, LOAD, REASON and the eight SCRATCH registers, and in TICKS its 1 us tick
generator, which software starts as on a Pico 2. Its microsecond and TIMER0's are
`soc_ticks.v`'s: the 12 cycles software writes, for the RP2350's 12 MHz reference, give
a microsecond of the SoC's clock on average, 12 and 13 cycles in turn at 12.5 MHz. When
it fires it resets the core and the peripherals, not the debug module nor itself: REASON
and SCRATCH keep their values for the image that starts again, and ENABLE is cleared. On
the RP2350 what it resets is chosen in PSM_WDSEL, nothing at reset; here PSM_WDSEL is
not there, a write to it is dropped, and the watchdog always resets as if every bit were
set. The debugger's resets reset the watchdog too, but for SCRATCH, which has no reset.
PAUSE_DBG0, set at reset, holds it while the debugger halts the core, as
`tools/fpga_run.py` does to read the results; PAUSE_DBG1 and PAUSE_JTAG do nothing here.

An image restarts from the SRAM as the run left it: `_start` does not set `.data` again
nor clear `.bss`. `sw/edf/SoakEDF.c`, the SoC's endurance test, reads REASON first and
stops if it is set, for the host to read why. It runs five periodic tasks and an
event-driven one, checks each deadline and a buffer, and a heartbeat feeds the
watchdog once a second; `tools/check_soak.py` checks what it leaves. Escapement's own
`SoakPico2.c`, on its own port, runs here without its second core (below).

In the simulation a second of the test is 40 ms (`SoakEDFSim.elf` and the two below).
The commands are in `SoakEDF.c`. On 2026-12-14:

| Image | What it does | Result |
|---|---|---|
| `SoakEDFSim.elf`, 3.8 million cycles | runs, the watchdog armed | 8 seconds without error |
| `SoakEDFHang.elf`, 2.4 million cycles | a task hangs at second 3, interrupts off | not reset yet |
| `SoakEDFHang.elf`, 2.7 million cycles | the same | reset by the time out, REASON TIMER |
| `SoakEDFForce.elf` | the heartbeat writes TRIGGER at second 3 | reset at once, REASON FORCE |

In both resets SCRATCH0 held the seconds of the run. Neither the pause nor the
debugger's resets are seen in the simulation, where the debug module is idle: they are
to be checked on the board, with the same images:

```sh
tools/fpga_run.py sw/edf/build-fpga/SoakEDF.elf --seconds 3600 --symbol SoakMarker \
    --symbol SoakSeconds --symbol SoakReason --symbol SoakScratch --symbol SoakLate \
    --symbol SoakOverruns --symbol SoakStalled --symbol SoakMemory --symbol SoakUnarmed \
    --symbol SoakSecond --dump SoakActivity 8 | tools/check_soak.py --seconds 3600
```

The block alone takes 327 LUT4, 67 flip-flops and 8 RAM cells. The whole SoC went
from 24,855 to 26,250 logic cells, 31 % of the LFE5U-85F, and from 15.46 to 15.81 MHz.
The thousand cells beyond the block are probably the synthesis's noise (`docs/edf.md`,
"Cost"), at the edge of the few percent seen there. `LatencyEDFW.elf` and
`LatencyTickWL.elf` give the same cycles on `soc_sim` with and without it.

## Escapement's port

Escapement's port to the RP2350's Hazard3 runs here unchanged: its kernel, its examples,
built by its own Makefile. Only the linker script differs, its SRAM cut from 520 KiB to
the SoC's 64. The SoC answers what the port reaches of the RP2350: TIMER0, the clocks'
setup, SIO, the GPIO, and core 1's launch.

```sh
make -C sw/edf port ESCAPEMENT=<a checkout of Escapement>   # into sw/edf/build-port/
fpga/build-sim/soc_sim sw/edf/build-port/LatencyPico2.elf
```

The build warns if that checkout is not at the commit `sw/deps.mk` pins, Escapement's
tag v0.2.0, or has changes; with `STRICT=1` it stops.

On `soc_sim`, 2026-12-15, Escapement at aeea68f, the two cores running:

| Image | What is checked | Result |
|---|---|---|
| `LatencyPico2` | from the alarm to the task, mean of 40 | 460.0 cycles |
| `IPCPico2`, 8 million cycles | the criteria of Escapement's `tools/pico2_check.py` | 1,198 and 667 records taken, none out of order; 484 slot buffer reads, none repeated nor torn; no register changed |
| `SoakPico2`, 40 million cycles | the same | 4 s, the eight parts active, no error |
| `FIFOCoresPico2`, 30 million cycles | the same | each core's 500 records taken once, their sums right, none torn nor out of order |
| `FourSlotCoresPico2`, 40 million cycles, `--tick-cycles 150` | the same | 8,544 reads, none torn nor backwards; the plain array torn 303 times |
| `ThreeSlotCoresPico2`, 40 million cycles, `--tick-cycles 150` | the same | 8,544 reads, none torn nor backwards; the plain array torn 291 times |
| `LitmusPico2`, 45 million cycles | `tools/check_litmus.py` | 53,390 rounds or more of each test, none weak, each with rounds where the cores overlapped |
| `TaskLEDPico2`, 3.5 million cycles | `tools/check_gpio.py` | below |
| `TestTimerEventPico2`, 1.6 million cycles | `tools/check_gpio.py` | below |

On 2026-12-14, with one core, `SoakPico2` ran with `--set SoakLaunchCore1 0`, which
skips its part between the cores, and gave 3 s, no error.

`FourSlotCoresPico2` and `ThreeSlotCoresPico2` read the buffer 32 times a millisecond
from a task whose deadline is the next millisecond. At 12.5 cycles a microsecond the
reads take longer than that, the task overruns and the kernel stops: 14 reads, then
nothing; at 18.75 MHz, on the board, 23 and 22 reads (2026-12-16). `--tick-cycles 150`
gives the timers' microsecond the 150 cycles of a Pico 2's, so the code has the time it
has there; the same for `FIFOCoresPico2`, which passes both ways. `pico2_check.py` wants
100,000 rounds of each litmus test and 5,000 reads of each buffer from the board's runs
of 10 to 20 s; the simulation, at some 16,000 cycles a second for the two cores, gives
what fits in under an hour. `tools/check_litmus.py` takes the same criteria, its
threshold of rounds an option.

`FIFOCoresPico2` found the SoC's one fault of the two cores' memory. Its first runs
lost a record of each core, and with `--tick-cycles 150` took 502 of one core's 500:
the SoC had no global exclusive monitor, every `sc.w` held, and both cores' operations
on one queue went through. With `soc_monitor.v` they pass.

`LatencyPico2` counts 460.9 cycles on `tb --no-contention --apb-waits 0 0`, the bench
without its wait states, and 491.9 with them. Its 480.9 of the README was v0.2.0-rc1's.

The GPIO show the schedule right and the clock slow. The periods of
`TestTimerEventPico2` hold, 4,990 to 5,010 us of 5,000 and exactly 10,000; its high
times do not, at 2 %: 1,059 to 1,060 us for 1,000 and 2,058 for 2,000. `TaskLEDPico2`'s
probe, GPIO 4, jitters by 47 us, its periods 1,953 to 2,047 us of 2,000. These are the
kernel's cycles, some 730 from an alarm to a pin and 580 of preemption, which at 12.5
cycles a microsecond here take 58 and 46 us, and on a Pico 2's 150 MHz 4.9 and 3.9
(soc_sim, 2026-12-16, TIMER0's microsecond 12 and 13 cycles in turn). With
`--chip-mhz 150`, which counts them so, both images pass; without it, they fail:

```sh
fpga/build-sim/soc_sim sw/edf/build-port/TaskLEDPico2.elf --cycles 3500000 \
    --instances 0xffffffff --gpio-log led.log
tools/check_gpio.py led.log --chip-mhz 150 --blink 4:1000:1000 --pulses 25 --pulses 2 \
    --pulses 3
fpga/build-sim/soc_sim sw/edf/build-port/TestTimerEventPico2.elf --cycles 1600000 \
    --instances 0xffffffff --gpio-log tte.log
tools/check_gpio.py tte.log --chip-mhz 150 --skip 20000 --blink 2:1000:4000 \
    --blink 3:2000:8000
```

`TaskWrapPico2` waits for the kernel clock's wrap, 2^30 us, some 18 minutes of
simulated time: not run. `tools/check_uart.py` runs the two UART examples:
`UARTEchoPico2` must send back the 1,675 bytes of the board check of Escapement, every
byte value among them, with no overrun, and every line `UARTSendersPico2` sends in 2 s
must come whole. The port's driver sets the PL011 for 115,200 baud from the RP2350's
12 MHz peripheral clock: at the SoC's 12.5 MHz the line runs at 120,000 baud, which
the FT231X of the board can take, 3 MHz divided by 25.

TIMER0, the clocks, SIO and the GPIO took the SoC from 27,707 logic cells to 29,021,
from 5,263 flip-flops to 5,595 and from 102 RAM cells to 148, and from 15.73 to 15.66
MHz, within the synthesis's noise (2026-12-14, one seed). It still meets its 12.5 MHz.

The second core, its ROM, the striped SRAM, the arbiter, SIO's second port and the
exclusive monitor took it to 55,733 logic cells, 66 % of the 85F, 10,287 flip-flops and
164 RAM cells, and to 14.49 MHz (2026-12-15, one seed): it still meets 12.5 MHz, by
16 %. The SRAM's 16 copies take 128 of the 208 block RAMs, the register files 4.

Three changes to the scheduler's unit and the interrupt controller (`docs/edf.md`,
"Cost") then took it to 46,019 cells, 55 % of the 85F, and to 17.16, 16.35 and 16.83
MHz on seeds 1 to 3, with no cycle added (2026-12-15): 31 % above 12.5 MHz at the
least. The interrupt lines the SoC does not have are gone: of the RP2350's 52, it keeps
TIMER0's 0 to 3 and the spare 46 to 51, which software forces.

Four more, in the core's stall and its PMP (`docs/edf.md`, "Cost"), took it to 20.88,
21.53 and 21.73 MHz with as many cells (2026-12-15): 67 % above 12.5 MHz at the least.
Of the PMP's eight dynamic regions the SoC keeps four, 0 to 3; Escapement's stack guard
takes region 0.

U-mode (`docs/umode.md`), with the cuts that came with it (the scheduler's prescaler on
16 bits, two breakpoints a core, the PMP's regions 8 to 10 off), then the bus's error,
HREADY and TIMER0's half cycle, leave it at 45,980 cells, 9,214 flip-flops and 132 RAM
cells, and at 22.96, 21.31 and 21.07 MHz on seeds 1 to 3 (2026-12-16, at 24967e4): 69 %
above 12.5 MHz at the least. `--router router2` was slower here: on U-mode alone, its
three seeds still had thousands of wires overused after 100 minutes, where router1
finishes in under an hour, and they were stopped. router1 stays, though one of its
seeds once ran for hours without converging too.

## On the board

A ULX3S v3.1.8, its LFE5U-85F marked `7BG381C`, its SDRAM a W9825G6KH-6 (32 MiB) and
its flash an IS25LP128 (16 MiB), on 2026-12-16. The SoC at 12.5 MHz, built from
9cbe0d3, placed and routed for speed grade 6 at 22.99 MHz. The images of `sw/edf` were
built against Escapement's checkout at a2e4716, four commits past v0.2.0, those of
its port against v0.2.0 itself (172f8e8), as `sw/deps.mk` pins; escapement-forth at
60d488c. Each step of `BOARD-CHECKS.md`, in its order:

| Step | Result |
|---|---|
| 1. The bitstream | loaded into the FPGA's SRAM; the LED blinks |
| 2. The debugger | IDCODE 0x41113043, two harts, core 0 halted |
| 3. `LatencyEDFW` | **23.0 cycles**, every instance 23, as in the simulation |
| 4. `CheckEDFW`, `CheckEDFWL`, `CheckTBSWL` | pass |
| 4. `CheckOverrunW`, `CheckBudgetW` | pass; task 0 37,543 to 37,549 cycles a run |
| 5. `SoakEDFHang`, `SoakEDFForce` | reset by the watchdog (timer, force), SCRATCH0 kept |
| 5. The pause | halted 10 s, the watchdog did not fire (0x50414B53) |
| 5. `SoakEDF`, an hour | 3,601 s, no error, no overrun, the eight parts active |
| 6. Escapement Forth in U-mode | the console as `check_forth.py`'s session: 50 runs in 50 ms, `slow` cut at each run, 0.9 % load |
| 6. The pins | GPIO 25 lights led 1; the six buttons read GPIO 10 to 15 |
| 6. The faults | at the console and in a slot, each stopped there; a word stuck, cut at its budget |
| 8. `PmpCheck`, `UmodeCheck`, `UpmpCheck` | pass; 6 faults; 14 traps and 0x600dcafe read back |
| 8. A step across a KEEP `mret` | to the slot's task, `dcsr` PRV 0, U-mode |
| 9. `LatencyPico2` | **460.0 cycles**, 459 to 462, as in the simulation |
| 9. `IPCPico2`, `FIFOCoresPico2`, `SoakPico2` | pass `pico2_check.py`'s criteria |
| 9. `LitmusPico2`, 20 s | 297,050 rounds of each test, none weak, each with overlaps |
| 7. I2C | not run: no sensor on J1 yet |

Not run either: the logic analyser on `TaskLEDPico2` and `TestTimerEventPico2`, and the
PL011 images of the port at 120,000 baud.

Then at 18.75 MHz, the same day: the SoC built from fbbefa7 with `SOC_KHZ=18750
TICK_US=8`, a tick of 150 cycles, placed and routed at 22.29 to 23.33 MHz on seeds 1 to
3, and the images built again for it. The figures in cycles did not move:

| Step | Result |
|---|---|
| 3. `LatencyEDFW` | **23.0 cycles**, every instance 23 |
| 4. `CheckEDFW`, `CheckEDFWL`, `CheckTBSWL`, `CheckOverrunW` | pass |
| 4. `CheckBudgetW` | pass; task 0 45,040 to 45,046 cycles a run, as in the simulation |
| 5. `SoakEDFHang`, `SoakEDFForce` | reset by the watchdog, SCRATCH0 kept |
| 5. `SoakEDF`, an hour | no error, no overrun, the eight parts active; it counted 4,501 of its seconds, which took 100,000 ticks, 0.8 s at 8 us: `SOAK_SECOND` now follows the tick, and 60 s count 61 |
| 6. Escapement Forth in U-mode | the session passes; `tk` 20 us at most, 31 before |
| 8. `PmpCheck`, `UmodeCheck`, `UpmpCheck` | pass |
| 9. `LatencyPico2` | **460.0 cycles** |
| 9. `IPCPico2`, `FIFOCoresPico2`, `SoakPico2` | pass |
| 9. `LitmusPico2`, 20 s | 445,664 rounds of each test, none weak |
| 9. `FourSlotCoresPico2`, `ThreeSlotCoresPico2` | overrun, as at 12.5 MHz: 23 and 22 reads ("Escapement's port") |
| 9. `UARTEchoPico2`, 180,000 baud | a line, the 256 byte values and 64 lines on each other's heels sent back whole |
| 9. `UARTSendersPico2`, 20 s | 31,127 lines on the port, every one whole, of 33,523 queued by the halt |

Escapement's soft kernel, the same evening at 18.75 MHz: `make -C sw/edf port
PORT_KERNEL=SOFT`, against v0.2.0, the bitstream of the run above.

| Image | Result |
|---|---|
| `LatencyPico2` | **573.0 cycles**, 571 to 573; the hard kernel 460.0 |
| `SoakPico2`, `IPCPico2`, `FIFOCoresPico2` | pass `pico2_check.py`'s criteria |
| `SoakFirmPico2` | passes `SoakPico2`'s criteria; over 30 s its (m,k)-firm task ran 2,403 mandatory and 3,407 optional instances, dropped 196, no error, 4,117 us at worst from an arrival to the end |

Three faults found on the board, none in the core's scheduling:

- **The unit's time ran on while the debugger halted the core.** Only the budget's
  count stopped. Over a halt of 2 s `EDFTIME` took 211,375 ticks, and every halt,
  OpenOCD's examination at `init` included, overran the periodic slots once each,
  whatever its length. The time now stops with the core, as `dcsr.stoptime` says
  (e359a70, `docs/edf.md`, "The unit"); since, a halt of 10 s overruns nothing.
- **OpenOCD crashed at `reset halt`**, on core 1's target, never examined:
  `ulx3s.cfg` creates it only on request (639925f).
- **A step from a hardware breakpoint** stops on the same instruction until the
  breakpoint is removed (`BOARD-CHECKS.md`, step 8).

The chip is marked for speed grade 7, faster than the grade 6 the SoC is placed for:
the frequencies above are on the safe side, and step 2 of `docs/ideas.md`'s road, the
faster clock, may place it for grade 7.

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image, and on 2026-12-16 they did. A difference on the board points to the
SoC or the tools, not the core.
