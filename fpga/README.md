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
- `soc_uart.v`: a UART at 0x40000000 on the data port, 115,200 baud by default, for
  a console; software polls it. It keeps 256 bytes received, as the board's serial
  link has no flow control. Its registers are in its header and in `sw/edf/uart.h`.
- `top.v`: the board's 25 MHz oscillator through a PLL to 12.5 MHz, a reset, and an
  LED that blinks once the PLL locks.
- `soc_sim.cpp`: the same SoC simulated by CXXRTL, the debug module idle, the UART's
  lines those of a terminal.
- `ulx3s/`: the board's pins (`ulx3s.lpf`, from emard/ulx3s's `ulx3s_v20.lpf`), its
  OpenOCD configuration through the FT231X of its USB port (`ulx3s.cfg`), and its
  FPGA, an LFE5U-85F (`board.mk`). Another board would be another such directory.

The register file has no reset here (`ESCAPEMENT_FPGA`), so it fits in block RAM.

## Build and run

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

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image. A difference on the board points to the SoC or the tools, not the
core.
