# The core on an FPGA

A small SoC to run the images of `sw/edf` on an ECP5 board and count their cycles
there, a ULX3S 85F. Not yet tried on a board: so far it is checked in simulation and
through place and route only.

## What is in it

- `soc.v`: the core, configured as `sim/rp2350`'s `tb-edfw` (Xh3edf and 16 register
  windows), with Hazard3's debug module, reached through the ECP5's own JTAG port.
- `soc_sram.v`: 64 KiB at 0x20000000 with no wait states on either port. Each port
  reads its own copy of the memory, so the two never wait for each other, as
  `tb-edfw --no-contention`. The RP2350 has wait states and port contention; the board
  does not.
- `soc_uart.v`: a UART at 0x40070000 on the data port, 115,200 baud by default, for
  a console; software polls it. It keeps 256 bytes received, as the board's serial
  link has no flow control. Its registers are in its header and in `sw/edf/uart.h`.
- `soc_i2c.v`: two I2C controllers, I2C0 at 0x40090000 and I2C1 at 0x40098000, with
  the registers of the RP2350's, so that Escapement Forth's I2C examples run here as
  they are. A master of 7-bit addresses; software polls it. Its SCL counts are in
  cycles of the RP2350's 150 MHz, whatever the SoC's clock, so the counts of a Pico 2
  give the same 100 kHz.
- `soc_chip.v`: the other registers of the RP2350 the examples reach: its chip id,
  RESETS, which holds the I2C controllers in reset as the RP2350 does, and IO_BANK0 and
  PADS_BANK0, which do nothing here. For Escapement's port, CLOCKS, XOSC and PLL_SYS,
  which say ready at once and change nothing: the SoC has one clock.
- `soc_timer.v`: the RP2350's TIMER0 at 0x400B0000, its four alarms on the IRQs 0 to
  3, with its microsecond from TICKS, as Escapement's port uses it.
- `soc_sio.v`: of the RP2350's SIO at 0xD0000000, what Escapement's port reaches on one
  core: CPUID, GPIO_OUT and GPIO_OE, the FIFO's status, and RISCV_SOFTIRQ on the core's
  soft interrupt.
- `soc_watchdog.v`: the RP2350's watchdog at 0x400D8000, with its microsecond from the
  TICKS block at 0x40108000, so that it is armed as on a Pico 2 (see below).
- `top.v`: the board's 25 MHz oscillator through a PLL to 12.5 MHz, a reset, and an
  LED that blinks once the PLL locks. GPIO 25, 2, 3 and 4, those Escapement's examples
  drive, light leds 1 to 4 and come out on gp[2] to gp[5] of the header J1.
- `soc_sim.cpp`: the same SoC simulated by CXXRTL, the debug module idle, the UART's
  lines those of a terminal, and on each I2C bus the devices of Escapement Forth's
  bench, a SHT4x at $44, an ADXL345 at $53 and a display at $3C, answering at the level
  of the lines.
- `ulx3s/`: the board's pins (`ulx3s.lpf`, from emard/ulx3s's `ulx3s_v20.lpf`), its
  OpenOCD configuration through the FT231X of its USB port (`ulx3s.cfg`), and its
  FPGA, an LFE5U-85F (`board.mk`). Another board would be another such directory.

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

## The console

On the board the UART goes through the FT231X of the USB port, the one OpenOCD uses
for JTAG: load the image, let OpenOCD quit, then open the serial port at 115,200 baud.
Whether the chip comes back to its serial mode once OpenOCD lets it go is to be seen on
the board.
In the simulation, `--input FILE` types a file and `--console` the keys, the terminal
raw (Ctrl-] ends):

```sh
make -C sw/edf fpga
fpga/build-sim/soc_sim sw/edf/build-fpga/UartEcho.elf --console
```

`sw/forth` builds Escapement Forth for the SoC, and `tools/check_forth.py` checks it
there. The simulation runs some 32,000 cycles a second, about 400 times slower than the
board: a millisecond takes a third of a second.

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
generator, which software starts as on a Pico 2. 12 cycles of the SoC's 12.5 MHz make
0.96 us, so the watchdog runs out 4 % early. When it fires it resets the core and the
peripherals, not the debug module nor itself: REASON and SCRATCH keep their values for
the image that starts again, and ENABLE is cleared. On the RP2350 what it resets is
chosen in PSM_WDSEL, nothing at reset; here PSM_WDSEL is not there, a write to it is
dropped, and the watchdog always resets as if every bit were set. The debugger's resets
reset the watchdog too, but for SCRATCH, which has no reset. PAUSE_DBG0, set at reset,
holds it while the debugger halts the core, as `tools/fpga_run.py` does to read the
results; PAUSE_DBG1 and PAUSE_JTAG do nothing here.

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
the SoC's 64. The SoC answers what the port reaches of the RP2350 on one core: TIMER0,
the clocks' setup, SIO, the GPIO.

```sh
make -C sw/edf port ESCAPEMENT=<a checkout of Escapement>   # into sw/edf/build-port/
fpga/build-sim/soc_sim sw/edf/build-port/LatencyPico2.elf
```

On `soc_sim`, 2026-12-14, Escapement at aeea68f:

| Image | What is checked | Result |
|---|---|---|
| `LatencyPico2` | from the alarm to the task, mean of 40 | 460.0 cycles |
| `IPCPico2`, 8 million cycles | the criteria of Escapement's `tools/pico2_check.py` | 1,198 and 667 records taken, none out of order; 484 slot buffer reads, none repeated nor torn; no register changed |
| `SoakPico2`, 32 million cycles, `--set SoakLaunchCore1 0` | the same | 3 s, the eight parts active, no error |
| `TaskLEDPico2`, 3.5 million cycles | `tools/check_gpio.py` | below |
| `TestTimerEventPico2`, 1.6 million cycles | `tools/check_gpio.py` | below |

`LatencyPico2` counts 460.9 cycles on `tb --no-contention --apb-waits 0 0`, the bench
without its wait states, and 491.9 with them. Its 480.9 of the README was v0.2.0-rc1's.
The other images that count in memory need the second core: `SoakPico2` skips its part
between the cores when `SoakLaunchCore1` is 0.

The GPIO show the schedule right and the clock slow. The periods of
`TestTimerEventPico2` hold, 4,990 to 5,010 us of 5,000 and exactly 10,000; its high
times do not, at 2 %: 1,061 us for 1,000 and 2,061 for 2,000. `TaskLEDPico2`'s probe,
GPIO 4, jitters by 48 us, its periods 1,951 to 2,049 us of 2,000. These are the kernel's
cycles, some 730 from an alarm to a pin and 580 of preemption, which at 12 cycles a
microsecond here take 61 and 48 us, and on a Pico 2's 150 MHz 4.9 and 3.9. With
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
simulated time: not run. The UART examples need the RP2350's PL011, which is not here.

TIMER0, the clocks, SIO and the GPIO took the SoC from 27,707 logic cells to 29,021,
from 5,263 flip-flops to 5,595 and from 102 RAM cells to 148, and from 15.73 to 15.66
MHz, within the synthesis's noise (2026-12-14, one seed). It still meets its 12.5 MHz.

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image. A difference on the board points to the SoC or the tools, not the
core.
