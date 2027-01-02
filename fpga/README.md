# The SoC

A small two-core system-on-chip that runs the images of `sw/edf`, Escapement's own
RP2350 port and Escapement Forth on an ECP5 board, a ULX3S 85F, and counts their
cycles there. It has the RP2350's addresses and registers where software looks, so
that code written for a Pico 2 runs on it unchanged. It runs at 18.75 MHz, and gives
on the board the cycle counts of its simulation.

This page describes the SoC and how to build, simulate and run it.
[BOARD-CHECKS.md](BOARD-CHECKS.md) is the procedure that checks a board, and
[docs/results.md](../docs/results.md#on-the-board) holds what a board gave.

- [What is in it](#what-is-in-it)
- [Memory map](#memory-map)
- [Interrupts](#interrupts)
- [Build and run](#build-and-run)
- [The simulated SoC](#the-simulated-soc)
- [The clock](#the-clock)
- [Memory](#memory)
- [Booting from the flash](#booting-from-the-flash)
- [The SDRAM](#the-sdram)
- [The bus](#the-bus)
- [The console](#the-console)
- [The I2C buses](#the-i2c-buses)
- [The pins](#the-pins)
- [The timer](#the-timer)
- [The watchdog](#the-watchdog)
- [Escapement's port](#escapements-port)
- [Tests](#tests)
- [Size and frequency](#size-and-frequency)
- [On the board](#on-the-board)
- [What should match](#what-should-match)

## What is in it

| File | Block |
|---|---|
| `soc.v` | the SoC: two cores, the debug module, the address decoding |
| `soc_rom.v`, `rom.S`, `rom.vh` | the boot ROM of both cores |
| `soc_sram.v` | 64 KiB of SRAM with four ports |
| `soc_qmi.v` | QMI: the flash through the XIP, and its direct mode |
| `soc_sdram.v` | the SDRAM's controller and its 4 KiB cache |
| `soc_arbiter.v` | the peripherals' bus, shared by the two cores |
| `soc_monitor.v` | the SRAM's global exclusive monitor |
| `soc_uart.v` | UART0, an Arm PL011 as on the RP2350 |
| `soc_link.v` | the console's line, shared by the USB port and the ESP32 |
| `soc_i2c.v` | two I2C controllers with the RP2350's registers |
| `soc_chip.v` | the other registers of the RP2350 that software reaches |
| `soc_timer.v`, `soc_ticks.v` | TIMER0 and its microsecond |
| `soc_sio.v` | SIO: CPUID, the GPIO, the FIFOs between the cores, the soft interrupts |
| `soc_io.v` | IO_BANK0: each pin's function and its interrupts |
| `soc_pwm.v` | the PWM slices of the pins brought out |
| `soc_spi.v` | SPI0, an Arm PL022 |
| `soc_watchdog.v` | the RP2350's watchdog |
| `top.v`, `clock.mk` | the board's top level: the PLL, the reset, the pins; the clock's setting |
| `soc_sim.cpp` | the same SoC simulated by CXXRTL |
| `test/` | benches of the blocks, under Icarus Verilog |
| `ulx3s/` | the board: its pins, its OpenOCD configuration, its FPGA |

**The cores.** Two cores, each configured as `sim/rp2350`'s `tb-edfw`: Hazard3 as on
the RP2350 with Xh3edf, 8 slots, and 16 register windows
([docs/edf.md](../docs/edf.md)). The register file has no reset here
(`ESCAPEMENT_FPGA`), so it fits in block RAM. Hazard3's debug module serves both
cores, reached through the ECP5's own JTAG port.

- Core 0 starts in the ROM, which boots it from the flash or the SRAM
  ([Booting from the flash](#booting-from-the-flash)).
- Core 1 starts in the ROM too, held in reset while the PSM's FRCE_OFF says so.
- Each core's `h3.unblock` wakes both.
- Of the PMP's eight dynamic regions each core keeps four, 0 to 3; regions 4 to 7,
  and the RP2350's hardwired 8 to 10, are off. Escapement's stack guard takes region
  0; the Forth in U-mode uses the four ([docs/umode.md](../docs/umode.md)).
- Core 1's parameters are core 0's, but for its reset vector and its hart id: the
  Makefile copies `hazard3_config_inst.vh` and checks that the copy differs on the
  reset vector's line alone.

**The board directory.** `ulx3s/` holds the board's pins (`ulx3s.lpf`, from
emard/ulx3s's `ulx3s_v20.lpf`), its OpenOCD configuration through the FT231X of its
USB port (`ulx3s.cfg`), and its FPGA, an LFE5U-85F (`board.mk`). OpenOCD sees the two
cores as two targets; core 0's is the one `tools/fpga_run.py` loads and resumes.
Another board would be another such directory, chosen with `BOARD=`.

## Memory map

The addresses are the RP2350's. Blocks marked "aliases" take the RP2350's atomic
aliases: the address plus 0x1000 XORs the value written into the register, plus
0x2000 sets its bits, plus 0x3000 clears them.

| Address | Block | Notes |
|---|---|---|
| 0x00000000 | boot ROM, 128 words | on the cores' instruction ports only |
| 0x10000000 | the flash through the XIP, 16 MiB | read only; a read while the direct mode is on gets ERROR |
| 0x11000000 | SDRAM, 32 MiB, cached | through 0x12ffffff; the RP2350's second QMI window |
| 0x20000000 | SRAM, 64 KiB | mirrored through 0x2fffffff |
| 0x40000000 | SYSINFO: CHIP_ID | aliases |
| 0x40010000 | CLOCKS | aliases; ready at once, changes nothing |
| 0x40018000 | PSM: FRCE_OFF bit 24, PROC1 | aliases; holds core 1 in reset; set at reset |
| 0x40020000 | RESETS: RESET, RESET_DONE | aliases; bits 4 and 5 hold the I2C controllers in reset |
| 0x40028000 | IO_BANK0 | aliases; FUNCSEL and the interrupts of the pins the board has |
| 0x40038000 | PADS_BANK0 | aliases; a word, does nothing |
| 0x40048000 | XOSC | aliases; ready at once |
| 0x40050000 | PLL_SYS | aliases; locked at once |
| 0x40070000 | UART0 (PL011) | no aliases |
| 0x40080000 | SPI0 (PL022) | no aliases |
| 0x40090000 | I2C0 | no aliases |
| 0x40098000 | I2C1 | no aliases |
| 0x400a8000 | PWM, slices 1, 2 and 4 | aliases |
| 0x400b0000 | TIMER0 | aliases |
| 0x400d0000 | QMI: DIRECT_CSR, DIRECT_TX, DIRECT_RX | aliases |
| 0x400d8000 | WATCHDOG | aliases |
| 0x40108000 | TICKS: the TIMER0 and watchdog generators | aliases |
| 0xd0000000 | SIO, a port for each core | no aliases; its 4 KiB mirrored through 0xdfffffff |

An address that no peripheral answers gets AHB's error response, so a load or a store
there faults (cause 5 or 7) instead of reading 0 or vanishing. Inside the range of
`soc_chip.v`, 0x40000000 to 0x4006ffff, an address without a register reads 0 and
drops what is written. The headers of the `soc_*.v` files list each block's registers
and what it leaves out.

The flash and the SDRAM are the board's: a 16 MiB IS25LP128, which also holds the
bitstreams, and a 32 MiB SDR SDRAM.

## Interrupts

| Line | Source | Core |
|---|---|---|
| IRQ 0 to 3 | TIMER0's four alarms | core 0 |
| IRQ 8 | PWM_IRQ_WRAP_0, a slice's wrap | core 0 |
| IRQ 21 | IO_IRQ_BANK0, the pins' levels and edges | core 0 |
| IRQ 33 | UART0 | core 0 |
| IRQ 46 to 51 | none: spare lines that software forces (Escapement's soft timer is 46) | |
| IRQ 64 to 79 | Xh3edf's 16 preemption levels | each core's own unit |
| soft interrupt | SIO's RISCV_SOFTIRQ | each core its own bit |
| timer interrupt | Xh3edf's overruns and budgets (`EDFOVR`) | each core's own unit |

The RP2350's other interrupt lines have no logic here (`IRQ_IMPLEMENTED` in
`sim/rp2350/config_rp2350.vh`): their bits of `meiea`, `meifa` and `meipra` read 0.
The RP2350's RISC-V timer is not here, so the core's timer input is tied off.

## Build and run

You need:

- [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) for the bitstream,
  the board and the block benches: yosys, nextpnr-ecp5, ecppll, ecppack,
  openFPGALoader, OpenOCD, Icarus Verilog. The Makefile looks for it in
  `~/opt/oss-cad-suite-20261212`, or in `OSS_CAD`.
- A RISC-V toolchain, `riscv64-elf-gcc`, for the images.
- For the simulated SoC alone: `yosys` on the `PATH` and a C++17 compiler.

`BOARD` defaults to `ulx3s`.

```sh
make -C sw/edf fpga                      # the images, with the stack at the top of 64 KiB
make -C fpga                             # fpga/build-ulx3s/top.bit
make -C fpga prog                        # load it into the FPGA (lost at power-off)
tools/fpga_run.py sw/edf/build-fpga/LatencyEDFW.elf
```

`tools/fpga_run.py` loads an image through OpenOCD, runs it, halts the core and
prints its results as the simulators do, so the checkers read them too
([tools/README.md](../tools/README.md)). Its docstring gives the command for
`CheckEDFW`.

Other targets of `fpga/Makefile`:

| Target | Does |
|---|---|
| `make sim` | builds `build-sim/soc_sim`, the SoC simulated |
| `make test` | runs the block benches ([Tests](#tests)) |
| `make rom` | assembles `rom.S` into `rom.vh`, which is kept in the repository so that the bitstream needs no RISC-V toolchain |
| `make clean` | removes `build-*` |

## The simulated SoC

`soc_sim.cpp` is the same SoC simulated by CXXRTL, the debug module idle. It loads an
image into the SRAM, starts core 0 at 0x20000000, and prints the results as
`sim/rp2350`'s bench does.

```sh
make -C fpga sim
fpga/build-sim/soc_sim sw/edf/build-fpga/LatencyEDFW.elf
```

The UART's lines are those of a terminal: what the SoC sends goes to stdout. On each
I2C bus are the devices of Escapement Forth's bench, a SHT4x at $44, an ADXL345 at
$53 and a display at $3C, answering at the level of the lines. On SPI0 is a flash that
answers its identification.

The board's flash and SDRAM are models at the level of their pins, written apart from
those of `test/` so that each checks the other's reading of the datasheets: an
IS25LP128, erased unless `--flash` gives it an image, and an SDRAM that counts any
command it should not take. Without `--flash` the ROM finds no image and starts the
one loaded into the SRAM.

| Option | Does |
|---|---|
| `--instances N` | with an image that has `Results`, stop once it counts N instances (100 by default) |
| `--cycles N` | stop after N cycles (200,000,000 by default) |
| `--no-stop` | run to `--cycles` whatever `Results` holds: neither the count of `--instances` nor a check's marker stops the run; for an image whose `Results` is no marker, as Escapement's examples (#2) |
| `--symbol NAME` | print the word at NAME at the end |
| `--dump NAME WORDS` | print WORDS words from NAME, as `dump NAME INDEX VALUE` |
| `--set NAME VALUE` | write the word at NAME before the core starts |
| `--gpio-log FILE` | log each change of the GPIO, as `CYCLE VALUE` (for `tools/check_gpio.py`) |
| `--input FILE` | send the file's bytes to the UART |
| `--paced` | after each CR, wait for the SoC to end a line before sending more |
| `--input-after N` | send nothing before cycle N, while the image sets the UART up |
| `--console` | send the keys typed, the terminal raw; Ctrl-] ends |
| `--i2c-log` | print each byte on the I2C buses to stderr |
| `--peek NAME`, `--peek-every N` | print a signal by its CXXRTL name at the end, and every N cycles |
| `--tick-cycles N` | make the timers' microsecond N cycles, whatever the image sets; 150 is a Pico 2's |
| `--pins VALUE` | the levels brought to the pins, which GPIO_IN reads; 0 unless given |
| `--pins-at CYCLE VALUE` | the pins' levels from that cycle on, a button pressed or let go |
| `--spi-loop` | SPI0's data out wired to its data in, as the board's jumper |
| `--spi-log` | print each byte on SPI0 to stderr |
| `--flash FILE` | a boot image of `tools/mkflash.py` at 0x400000 in the flash, which core 0 boots; the ELF then gives only the symbols |
| `--masking` | print, for each core, each place that masks the interrupts: the sections, the cycles masked and the longest, those with an interrupt held back, the waits and the longest; and each place that takes a source out of `mie` |
| `--flash-busy CYCLE` | the flash busy from the start until that cycle, as after an erase cut short by a reset; the ROM gives up after 2^20 reads of its status |

`--masking` tells where interrupts wait on the software. A section begins as
`mstatus.MIE` falls, at a `csrc` of the code, given by the function and the PC in decode
a few instructions on, or at a trap's entry, `trap:irq11` a device's or the scheduler's.
It ends as `MIE` rises, or at debug mode, which counts as neither. `soc_sim` counts
apart the cycles in which an interrupt enabled in `mie` is pending, held back by `MIE`
alone; within a trap's section the interrupt being served counts until its handler takes
it. What Xh3irq's priorities hold back is not pending, and is not counted. Apart from
these, `mie11:` marks a place that takes source 11, the external interrupts, out of
`mie` once it was enabled there, as escapement-forth's `ForthMask` does; `mie3:` and
`mie7:` the software's and the timer's. Each source has its own sections, which end as
it is back, and count the cycles it was pending meanwhile.

With an image that has `Results`, `soc_sim` exits with status 1 if it runs out of
cycles before the instances asked for.

The simulation runs some 32,000 cycles a second with one core running, and some
16,000 with two: several hundred times slower than the board. A millisecond of the
SoC takes about half a second.

## The clock

`clock.mk` sets the SoC's clock, `SOC_KHZ`, 18,750 by default, and the kernel's tick,
`TICK_US`, 8 us: 150 cycles, as on the RP2350. The Makefiles of `fpga`, `sw/edf` and
`sw/forth` include it, and the tools read it (`tools/soc_clock.py`). From it come:

- the PLL, which `ecppll` generates into `build-gen/` and must reach exactly from the
  board's 25 MHz;
- TIMER0's and the watchdog's microsecond;
- the UART's divisor at reset, for 115,200 baud;
- the I2C's weight of a cycle: 150 MHz over the clock, so the clock must divide
  150 MHz;
- the kernel's `EDF_TICK_CYCLES` and the Forth's time.

18.75 MHz is 25 MHz times 3/4; it divides 150 MHz, and leaves 8.6 % of margin on the
worst of four placements (2027-01-01).

To build for another clock, set both on make's command line, the same for each:

```sh
make -C fpga SOC_KHZ=12500 TICK_US=10             # the first board runs' clock
make -C sw/edf -B fpga SOC_KHZ=12500 TICK_US=10   # -B: the images do not follow it
```

`sw/forth` takes a tick of 150 cycles alone, that of Escapement's kernel under it, and
refuses another: at 12.5 MHz, `TICK_US=12`.

`clock.mk` refuses a tick that is not a whole number of cycles, and a clock that does
not divide 150 MHz. The tools take `SOC_KHZ` from the environment.

Escapement's port sets its UART for 115,200 baud from a 12 MHz clock: at another
clock its line runs at 115,200 times the clock over 12 MHz, 180,000 baud at 18.75
MHz and 120,000 at 12.5 MHz.

`top.v` takes the board's 25 MHz oscillator through the PLL, makes the reset, and
blinks an LED at about 2.2 Hz once the PLL locks.

## Memory

**The SRAM** (`soc_sram.v`): 64 KiB at 0x20000000 with four ports, the two cores'
instruction and data ports, and no wait states on reads. The RP2350 has wait states
on its bus; the SoC does not.

- The words are striped four ways on address bits 3:2, as the RP2350's banks, and
  each stripe has a copy for each port to read.
- A write lands in all four copies of its stripe. When both cores write the same
  stripe in the same cycle, one of them waits a cycle, each in turn.
- A read sees a write that lands in its own cycle.

**The boot ROM** (`soc_rom.v`, `rom.S`): 128 words at 0, on the instruction ports.
Core 0 boots from it ([below](#booting-from-the-flash)). Core 1 does there what the
RP2350's bootrom does on core 1: it waits for core 0's launch sequence through the
SIO FIFOs, then sets `mtvec` and `sp` and jumps to the entry point core 0 gave.

**After a reset**, an image restarts from the SRAM as the run left it: `_start` does
not set `.data` again nor clear `.bss`. `tools/fpga_run.py` clears an image's `.bss`
before it loads it; OpenOCD's `load_image` alone does not, so a command that uses it
clears the SRAM first (`mww 0x20000000 0 16384`): with an image in the flash, the ROM
has run it before the debugger connects.

## Booting from the flash

Core 0 starts in the ROM (`rom.S`), which chooses, in order:

1. **FIRE1 held** (GPIO 10): the SRAM at 0x20000000, the flash left alone. The way out
   of a bad image in the flash.
2. **A RAM image asked through the watchdog's scratch registers**, as the pico-sdk
   asks the RP2350's bootrom for one (SCRATCH4 and 7 0xb007c0d3, SCRATCH6 3, SCRATCH2
   the entry): there. `tools/fpga_run.py` asks one, so that a reset by the watchdog
   starts the debugger's image again and not the flash's.
3. **A boot image in the flash** at 0x400000, above the board's two bitstreams: copied
   into the SRAM, its sum checked, then run. A wrong size or sum, or a flash still busy
   after 2^20 reads of its status, stops the core in the ROM, where the debugger finds
   it.
4. **Otherwise** the SRAM at 0x20000000, as without a flash.

`tools/mkflash.py` makes a boot image from an ELF: a header (the magic "ESCB", the
size, the entry, an FNV-1a sum of the size, the entry and the words), then the SRAM's bytes from 0x20000000,
`.bss` as zeros, 64 KiB at most. `sw/edf/FlashWrite.c` writes it from the SoC itself
and reads it back:

```sh
tools/mkflash.py sw/edf/build-fpga/LatencyEDFW.elf latency.flash
make -C sw/edf fpga FLASH_IMAGE=$PWD/latency.flash
tools/fpga_run.py sw/edf/build-fpga/FlashWrite.elf --symbol Written --symbol Errors --symbol Done
make -C fpga prog                        # the image runs alone, its output on the console
```

Nothing is written below 0x400000, where the board keeps its bitstreams.

**The QMI** (`soc_qmi.v`) reads the flash at 0x10000000 through the XIP with command
0x03, a word in some 130 cycles, uncached. Its direct mode is the RP2350's, as the
pico-sdk's flash functions drive it: DIRECT_CSR with EN, BUSY, ASSERT_CS0N and the
FIFOs' flags, DIRECT_TX with NOPUSH, DIRECT_RX. While EN is set the XIP answers ERROR,
so code that programs the flash runs from the SRAM. SCK is the clock halved, 9.4 MHz.
After a reset, 8 pulses of SCK with CS high end whatever the flash was doing. Not
here: the QMI's timing and M0/M1 registers, the quad modes, the second chip select,
the XIP's cache.

## The SDRAM

`soc_sdram.v` puts the board's 32 MiB at 0x11000000, where the RP2350 has its PSRAM,
behind a cache of 4 KiB in block RAM: direct mapped, 256 lines of 16 bytes, shared by
the two cores.

| Access | Cycles of the data phase |
|---|---:|
| a read that hits | 1 |
| a read that misses | 6, the rest of the line following in 5 more |
| a write, the SDRAM free | 1 |
| a refresh, every 7 us | up to 4 before the next access to the SDRAM |

- **Write-through.** A write goes to the SDRAM at once, and into its line if the line
  is cached; nothing is ever dirty, and a write does not bring its line in.
- **Closed page.** Each access opens its row and closes it, so a miss costs the same
  whatever came before.
- **A miss** reads a burst of 8 halfwords from the word asked, which the core gets
  first; the next access waits for the end of the line.
- **The SDRAM's clock** is the SoC's, inverted. With CAS latency 2 a beat is taken half
  a cycle after the SDRAM's edge that puts it out. A first version took it a cycle late
  and read each word's second halfword twice: the board found it, the two models had
  made the same mistake.
- **At power-on** the controller initialises the SDRAM (200 us, PRECHARGE ALL, 8
  refreshes, the mode) and empties the cache; an access waits meanwhile. A core's reset
  touches neither.

The cache pays off on code and data that stay put: the Forth with all its data in the
SDRAM runs 7 % slower than from the SRAM, against 126 % without the cache
([sw/forth/README.md](../sw/forth/README.md#memory)). Reads scattered over more than
4 KiB pay the miss each time: 12.3 cycles a read in `MemCheck`, against 8.2 without
the cache. An exclusive access to the SDRAM gets ERROR, as anywhere but the SRAM.

## The bus

**The arbiter** (`soc_arbiter.v`) shares the peripherals between the two cores. When
both reach a peripheral in the same cycle, core 1 waits a cycle; the one held then
goes out before any new one, so core 0 may wait a cycle after it. SIO has a port for
each core instead.

- Core 1 is reset a cycle after it is asked to be, starting no transfer in that
  cycle: a write in its data phase completes, one still waiting for the SRAM or the
  arbiter is dropped.
- An address no peripheral answers gets AHB's error. The SRAM and SIO still answer at
  their mirrors.
- The peripherals act on a data phase only once HREADY ends it, ready for a master or
  a slave that waits. The SRAM's read registers do not yet, which a DMA would need.

**The exclusive monitor** (`soc_monitor.v`) is the SRAM's global one, as the RP2350's
bus has one, for `lr.w`, `sc.w` and the AMOs between the cores. Hazard3 keeps only a
local monitor, and takes from the bus whether an exclusive access held.

- An `sc.w` holds only if no write of the other core reached its 8-byte granule since
  the `lr.w`; one that fails does not write.
- A write through the SRAM's mirror clears a reservation of the address below it.
- An exclusive access or an AMO anywhere but the SRAM faults.

## The console

**The UART** (`soc_uart.v`) is UART0 of the RP2350 at 0x40070000, an Arm PL011 with
its registers, FIFOs and interrupts, on line 33 of core 0: as much of it as
Escapement's driver and a polled console use. It leaves reset set for 115,200 baud
at the SoC's clock, so that the console works unset. Its receive FIFO keeps 256
bytes, not 32, as the board's serial link has no flow control. What it leaves out is
in its header; `sw/edf/uart.h` polls it.

**On the board** the UART goes through the FT231X of the USB port, the one OpenOCD
uses for JTAG:

1. Load the image and let OpenOCD quit. The chip then stays in OpenOCD's bit-bang
   mode, and the port echoes each byte with bits 0, 1 and 3 set.
2. Run `$OSS_CAD/bin/openFPGALoader -b ulx3s --detect`, which puts the chip back to
   serial without stopping the core.
3. Open the serial port at 115,200 baud.

**Over Bluetooth**, the board's ESP32 carries the console, with a firmware of its own
([esp32/](../esp32/README.md)). `soc_link.v` gives it the console while a page is
connected and listens, and the FT231X's DTR is released. A terminal raises it as it opens the port;
OpenOCD leaves it raised, and step 2 above releases it. The bitstream starts the ESP32 even with another
firmware, which could hold the JTAG pins they share: `BOARD-CHECKS.md`, step 1.

**In the simulation**, `--input FILE` types a file and `--console` the keys:

```sh
make -C sw/edf fpga
fpga/build-sim/soc_sim sw/edf/build-fpga/UartEcho.elf --console
```

**Escapement Forth.** `sw/forth` builds Escapement Forth for the SoC, and
`tools/check_forth.py` checks it on the simulated SoC
([sw/forth/README.md](../sw/forth/README.md)). Its words run in U-mode
([docs/umode.md](../docs/umode.md)): the PMP keeps them off the kernel, a word that
faults is stopped there, and so is a word of C stuck in a slot, at the kernel's
budget. `make -C sw/forth machine` builds it all in M-mode instead
(`build-m/forth.elf`). The SoC's PMP reads R from bit 2 of a region's configuration
and X from bit 0, as the RP2350's does (its erratum E6).

## The I2C buses

`soc_i2c.v` gives two I2C controllers, I2C0 at 0x40090000 and I2C1 at 0x40098000,
with the registers of the RP2350's, so that Escapement Forth's I2C examples run here
as they are. Each is a master of 7-bit addresses; software polls it, as it has no
interrupt line. Its SCL counts are in cycles of the RP2350's 150 MHz, whatever the
SoC's clock, so the counts of a Pico 2 give the same 100 kHz.

On the ULX3S, I2C0 is on gp[0] (SDA) and gn[0] (SCL) of the header J1, I2C1 on gp[1]
and gn[1], with 3.3 V and GND beside them, for a Grove I2C hub. The FPGA pulls the
lines up weakly; the hub's own pull-ups are what make 100 kHz work.

`sw/edf/I2cCheck.c` scans both buses and reads the SHT4x and the ADXL345 from C, and
`tools/check_forth.py --i2c` types `i2c.fs` and `sht4x.fs`, unchanged, at the Forth's
console. Both pass in the simulation, and `adxl345.fs` does too, typed after `i2c.fs`
(`--accel`).

`hub.fs` serves both sensors and the display on one bus (`--display`). When it ran
its word every millisecond, as it did on an RP2350, every run here went over the
trial's budget of a tenth of the period, 100 us, and was cut. Since
escapement-forth's pull request #64 it runs it every 10 ms on every chip
([docs/results.md](../docs/results.md#escapements-port-on-the-simulated-soc) has the
figures).

On the ULX3S, on 2026-12-17, I2C0 read a SHT4x and an ADXL345 and wrote a display, on a
Grove hub on J1 ([docs/results.md](../docs/results.md)).

## The pins

`soc_sio.v` has SIO's GPIO_IN, GPIO_OUT and GPIO_OE. On the ULX3S (`top.v`):

- GPIO 25, 2, 3 and 4, those Escapement's examples drive on a Pico 2 (the LED, two
  flags and the probe), light leds 1 to 4 and come out on gp[2] to gp[5] of the
  header J1, for a logic analyser.
- GPIO 15 and 20, those the tour of escapement-forth's web page drives, light leds 5
  and 6. GPIO 15 is RIGHT too: held, it reads high, driven or not, its led as driven.
- The buttons FIRE1, FIRE2, UP, DOWN, LEFT and RIGHT are GPIO 10 to 15, high when
  pressed. GPIO 9 is high while the console is over Bluetooth: GPIO_IN reads it, and
  IO_BANK0 has no events for it.
- SPI0 is on J1: gp[6] its data out, gn[6] its data in (pulled up), gp[7] its clock,
  gn[7] its select.

GPIO_IN reads the board's inputs ORed with the pins driven, two cycles late,
undebounced.

Escapement's port uses none of the three blocks below yet. The Forth drives the PWM and
SPI0 with escapement-forth's `examples/pwm.fs` and `examples/spi.fs`. Each block keeps of
the RP2350 what the pico-sdk's `hardware_gpio`, `hardware_pwm` and `hardware_spi` write,
and its header lists what it leaves out.

**The pins' interrupts** (`soc_io.v`). For each pin the board has, IO_BANK0's four
events: the two levels as they are, and the two edges, kept until 1 is written to
them. PROC0_INTE enables them on IO_IRQ_BANK0, line 21 of core 0; core 1 has no
external interrupt here. The events follow GPIO_IN, so a pin the SoC drives raises
its own, and a button's press gives several edges. A pin the board does not have reads
FUNCSEL 0x1f and no events.

**The PWM** (`soc_pwm.v`). Slices 1, 2 and 4, those of the pins brought out: GPIO 2 is
1A, 3 is 1B, 4 is 2A and 25, led 1, is 4B. A pin is the PWM's while its FUNCSEL is 4.
The divider counts cycles of the RP2350's 150 MHz, as the I2C's do: a DIV of 8 or more
gives a Pico 2's period, below 8 the counter counts every cycle of the SoC. A wrap
raises PWM_IRQ_WRAP_0, line 8. Free-running only.

**SPI0** (`soc_spi.v`). A polled master with the PL022's registers: frames of 4 to 16
bits in the four modes, FIFOs of 8, the loop inside, no interrupt. A bit takes CPSDVSR
x (1 + SCR) cycles, so 9.375 MHz at most. With SPH 0 the select rises between frames,
as on the PL022: a device that wants it held over several bytes takes mode 3, or a
GPIO as its select.

`GpioCheck`, `PwmCheck` and `SpiCheck` check each in the simulation, images without
the kernel with their own trap handler (`sw/edf/io.h`). `DeviceTask` checks a pin's
edge that releases a task of the kernel, built with `EDF_DEVICES`
([docs/edf.md](../docs/edf.md#the-kernel)).

## The timer

`soc_timer.v` is the RP2350's TIMER0 at 0x400b0000, its four alarms on the IRQs 0 to
3 of core 0, with its microsecond from the TICKS block, as Escapement's port uses it.
The kernel of `sw/edf` does not use it: its time is the scheduler's.

The microsecond is `soc_ticks.v`'s, shared with the watchdog. The 12 cycles software
writes, for the RP2350's 12 MHz reference, give a microsecond of the SoC's clock on
average: 18 and 19 cycles in turn at 18.75 MHz. Any other value is taken as that
many cycles exactly. TIMER0 stops while either core is halted by the debugger
(DBGPAUSE, 0x6 at reset).

## The watchdog

`soc_watchdog.v` has the RP2350's registers: CTRL with ENABLE, TRIGGER, the pauses
and the time left, LOAD, REASON and the eight SCRATCH registers, and in TICKS its
1 us tick generator, which software starts as on a Pico 2.

- **When it fires** it resets the cores and the peripherals, not the debug module nor
  itself: REASON and SCRATCH keep their values for the image that starts again, and
  ENABLE is cleared.
- **What it resets.** On the RP2350 that is chosen in PSM_WDSEL, nothing at reset.
  Here PSM_WDSEL is not there, a write to it is dropped, and the watchdog always
  resets as if every bit were set.
- **The debugger.** The debugger's resets reset the watchdog too, but for SCRATCH,
  which has no reset. PAUSE_DBG0, set at reset, holds the watchdog while the debugger
  halts core 0, as `tools/fpga_run.py` does to read the results, and PAUSE_DBG1 while
  it halts core 1; PAUSE_JTAG does nothing here.

`sw/edf/SoakEDF.c`, the SoC's endurance test, reads REASON first and stops if it is
set, for the host to read why. It runs five periodic tasks and an event-driven one,
checks each deadline and a buffer, and a heartbeat feeds the watchdog once a second;
`tools/check_soak.py` checks what it leaves. Three variants take a second of 4,000
ticks, 32 ms, for the simulation: `SoakEDFSim.elf`, `SoakEDFHang.elf`, in which a
task hangs with interrupts off at second 3, and `SoakEDFForce.elf`, whose heartbeat
writes TRIGGER at second 3. The commands are at the top of `SoakEDF.c`.

Neither the pause nor the debugger's resets are seen in the simulation, where the
debug module is idle: `BOARD-CHECKS.md`, step 5, checks them on the board.

## Escapement's port

Escapement's port to the RP2350's Hazard3 runs here unchanged: its kernel, its
examples, built by its own Makefile. Only the linker script differs, its SRAM cut
from 520 KiB to the SoC's 64. The SoC answers what the port reaches of the RP2350:
TIMER0, the clocks' setup, SIO, the GPIO, the UART, and core 1's launch. On this
port the tasks are scheduled in software; Xh3edf is not used.

```sh
make -C sw/edf port ESCAPEMENT=<a checkout of Escapement>   # into sw/edf/build-port/
fpga/build-sim/soc_sim sw/edf/build-port/LatencyPico2.elf
```

- The build warns if that checkout is not at the commit `sw/deps.mk` pins, or has
  changes; with `STRICT=1` it stops.
- `PORT_KERNEL=SOFT` builds Escapement's soft kernel instead, into
  `sw/edf/build-port-soft/`.
- `make -C sw/edf target` builds Escapement's target for this core instead, which leaves
  the scheduling to Xh3edf, into `sw/edf/build-port-xh3edf/`. Its `LatencyPico2` takes
  68 cycles where the port takes 460.0, in the simulation and on the board.

**What a slower clock changes.** The kernel's own delays are cycles, and the SoC
runs 18.75 to the microsecond where a Pico 2 runs 150.

- `FourSlotCoresPico2` and `ThreeSlotCoresPico2` read their buffer 32 times a
  millisecond from a task whose deadline is the next millisecond. Here the reads take
  longer than that, the task overruns and the kernel stops. `--tick-cycles 150` gives
  the timers' microsecond the 150 cycles of a Pico 2's, so the code has the time it
  has there; `FIFOCoresPico2` passes both ways.
- The GPIO show the schedule right and the clock slow: periods hold, but a delay of
  some 700 cycles from an alarm to a pin is 4.7 us on a Pico 2 and 37 us here, past
  the 2 % a millisecond allows. `tools/check_gpio.py --chip-mhz 150` counts each span's
  distance from its target in the chip's time instead:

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

**The criteria.** Escapement's `tools/pico2_check.py` wants 100,000 rounds of each
litmus test and 5,000 reads of each buffer from the board's runs of 10 to 20 s; the
simulation gives what fits in under an hour. `tools/check_litmus.py` takes the same
criteria, its threshold of rounds an option. `tools/check_uart.py` runs the two UART
examples: `UARTEchoPico2` must send back the 1,675 bytes of the board check of
Escapement, every byte value among them, with no overrun, and every line
`UARTSendersPico2` sends in 2 s must come whole.

[docs/results.md](../docs/results.md#escapements-port-on-the-simulated-soc) gives
what each image gave in the simulation and on the board.

## Tests

`make -C fpga test` runs, under Icarus Verilog, the benches of the blocks the two
cores share (`tb_sram`, `tb_sio`, `tb_arbiter`, `tb_monitor`, `tb_live1`), of the
UART (`tb_uart`), of the console's two lines (`tb_link`), of the microsecond (`tb_ticks`), of the pins' interrupts, the PWM
and SPI0 (`tb_io`, `tb_pwm`, `tb_spi`), of the QMI against a model of the IS25LP128
(`tb_qmi`), of the SDRAM's controller and its cache against a model of the SDRAM that
checks its timings (`tb_sdram`), and of the scheduler unit under a debugger's halt
(`sim/unit/tb_edf_halt.v`), when `EDFCFG` clears a slot's releases
(`sim/unit/tb_edf_clear.v`), under deadline-monotonic priorities
(`sim/unit/tb_edf_dm.v`) and with (m,k)-firm slots (`sim/unit/tb_edf_mk.v`). Each prints `ok` or its first
differences, and the target fails on one.
[docs/verification.md](../docs/verification.md#the-soc) says what each checks.

## Size and frequency

Placed and routed for the LFE5U-85F at speed grade 6, the SoC takes 51,609 logic
cells, 61 % of the FPGA, 11,496 flip-flops and 137 of the 208 block RAMs, and reaches
20.36 to 21.56 MHz on four seeds when built for 18.75 MHz, 8.6 % of margin at worst
(2027-01-01); not every seed routes. The SRAM's 16 copies take 128 block RAMs, the
register files 4, the SDRAM's cache 5. The board's chip is of speed grade 7:
placed for it, the SoC with the flash and the SDRAM reached 23.77 to 24.46 MHz.
[docs/results.md](../docs/results.md#the-soc) follows the SoC's size and frequency
block by block, with the changes that took it from 14.5 MHz to there.

## On the board

On 2026-12-16 the SoC ran on a ULX3S v3.1.8 (LFE5U-85F, marked `7BG381C`), at 12.5
MHz and then at 18.75 MHz. Each step of `BOARD-CHECKS.md` passed at both clocks,
except step 7, the I2C, not run for want of a sensor. The figures in cycles were the
simulation's, and did not move with the clock:

| Image | Board |
|---|---|
| `LatencyEDFW` | 23.0 cycles, every instance 23 |
| `LatencyPico2`, Escapement's port, hard kernel | 460.0 cycles |
| `LatencyPico2`, Escapement's port, soft kernel | 573.0 cycles |
| `SoakEDF` | an hour without error at each clock |
| `LitmusPico2`, 20 s at 18.75 MHz | 445,664 rounds of each test, none weak |

The board found three faults, none in the core's scheduling: the scheduler's time
ran on while the debugger halted the core (fixed); OpenOCD crashed at `reset halt`
on core 1's target (worked around in `ulx3s.cfg`); and a step from a hardware
breakpoint stops on the same instruction until the breakpoint is removed.

On 2026-12-25 the steps passed again, but the I2C and what needs a hand on the board, not
run again, with Escapement's kernel on Xh3edf besides: 68.0 cycles, 39.0 with the
windows.

[docs/results.md](../docs/results.md#on-the-board) has every step's result, the
commits each run was built from, and what was not run.

## What should match

The board, `soc_sim` and `tb-edfw --no-contention` should give the same cycle counts
for the same image, and on 2026-12-16 they did. A difference on the board points to
the SoC or the tools, not the core.
