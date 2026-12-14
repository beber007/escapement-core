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
  PADS_BANK0, which do nothing here.
- `soc_watchdog.v`: the RP2350's watchdog at 0x400D8000, with its microsecond from the
  TICKS block at 0x40108000, so that it is armed as on a Pico 2 (see below).
- `top.v`: the board's 25 MHz oscillator through a PLL to 12.5 MHz, a reset, and an
  LED that blinks once the PLL locks.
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
watchdog once a second; `tools/check_soak.py` checks what it leaves. Escapement's
`SoakPico2.c` does not run here: it needs the RP2350's timer, its second core and parts
of Escapement this kernel does not have.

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

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image. A difference on the board points to the SoC or the tools, not the
core.
