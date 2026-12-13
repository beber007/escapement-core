# The core on a Colorlight i9

A small SoC for the Colorlight i9 v7.2 (Lattice LFE5U-45F), to run the images of
`sw/edf` on real hardware and count their cycles there. Not yet tried on a board: so
far it is checked in simulation and through place and route only.

## What is in it

- `soc.v`: the core, configured as `sim/rp2350`'s `tb-edfw` (Xh3edf and 16 register
  windows), with Hazard3's debug module, reached through the ECP5's own JTAG port.
- `soc_sram.v`: 64 KiB at 0x20000000 with no wait states on either port. Each port
  reads its own copy of the memory, so the two never wait for each other, as
  `tb-edfw --no-contention`. The RP2350 has wait states and port contention; the board
  does not.
- `top.v`: the 25 MHz oscillator through a PLL to 12.5 MHz, a reset, and the LED,
  which blinks once the PLL locks.
- `colorlight-i9.lpf`: the clock and LED pins, from litex-boards. Check them against
  the version printed on your board.
- `colorlight-i9.cfg`: OpenOCD, through the CMSIS-DAP of the extension board.
- `soc_sim.cpp`: the same SoC simulated by CXXRTL, the debug module idle.

The register file has no reset here (`ESCAPEMENT_FPGA`), so it fits in block RAM.

## Build and run

The tools come from the OSS CAD Suite; the Makefile looks for it in
`~/opt/oss-cad-suite-20261212`, or in `OSS_CAD`.

```sh
make -C sw/edf fpga                      # the images, with the stack at the top of 64 KiB
make -C fpga/colorlight-i9               # build/top.bit
make -C fpga/colorlight-i9 prog          # load it into the FPGA (lost at power off)
tools/fpga_run.py sw/edf/build-fpga/LatencyEDFW.elf
```

`tools/fpga_run.py` loads an image through OpenOCD, runs it, halts the core and
prints its results as the simulator does, so `tools/check_edf.py` reads them too. Its
docstring gives the command for `CheckEDFW`.

To run the same image on the simulated SoC:

```sh
make -C fpga/colorlight-i9 sim
fpga/colorlight-i9/build/soc_sim sw/edf/build-fpga/LatencyEDFW.elf
```

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image. A difference on the board points to the SoC or the tools, not the
core.
