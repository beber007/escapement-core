# Checking a board

The procedure to check the SoC on a ULX3S, in order: each step needs the ones before.
Every image also runs on `soc_sim`, which should give the same cycles; the expected
results below are the simulation's. A difference points to the SoC, the tools or the
board, not the core ([README.md](README.md), "What should match").

The results of the first board, on 2026-12-16, are in
[docs/results.md](../docs/results.md#on-the-board).

- [Before you start](#before-you-start)
- [1. The bitstream](#1-the-bitstream)
- [2. The debugger](#2-the-debugger)
- [3. Latency](#3-latency)
- [4. The scheduler](#4-the-scheduler)
- [5. The watchdog](#5-the-watchdog)
- [6. The console and Escapement Forth](#6-the-console-and-escapement-forth)
- [7. I2C](#7-i2c)
- [8. The PMP, U-mode and the bus's errors](#8-the-pmp-u-mode-and-the-buss-errors)
- [9. Escapement's port](#9-escapements-port)
- [10. The pins: interrupts, PWM and SPI](#10-the-pins-interrupts-pwm-and-spi)
- [11. The flash and the SDRAM](#11-the-flash-and-the-sdram)
- [Afterwards](#afterwards)

## Before you start

The tools are those of [README.md](README.md), "Build and run". The commands below
run from the repository's root, with `OSS_CAD` set to the OSS CAD Suite:

```sh
export OSS_CAD=~/opt/oss-cad-suite-20261212
```

Build everything once:

```sh
make -C sw/edf fpga
make -C fpga            # fpga/build-ulx3s/top.bit
make -C fpga sim        # to compare with the simulation
```

`tools/fpga_run.py` prints the commits of the three projects on stderr before each
run. Keep them with the figures.

## 1. The bitstream

```sh
make -C fpga prog
```

The LED blinks at about 2.2 Hz at 18.75 MHz: the PLL locked and the reset was
released. If it does not, check `ulx3s/ulx3s.lpf` against the board's revision before
anything else.

The bitstream also starts the board's ESP32, with whatever firmware it holds, and the
ESP32 shares the FPGA's JTAG pins. If the next step finds no TAP, turn it off by the jumper
J3. The firmware of [esp32/](../esp32/README.md) leaves these pins alone, but its loading
starts with a bitstream, which goes through the same JTAG.

## 2. The debugger

```sh
$OSS_CAD/bin/openocd -f fpga/ulx3s/ulx3s.cfg -c init -c halt -c "reg pc" -c shutdown
```

OpenOCD finds the TAP of the LFE5U-85F (IDCODE 0x41113043) and halts core 0. If the
IDCODE differs, the board has another FPGA: change `ulx3s.cfg` and `board.mk`.

Core 1 is held in reset until an image launches it, so its target is created only
with `-c "set CORE1 1"` before `-f`, deferred; `lfe5u85.hazard3.cpu1 arp_examine`
examines it once it runs. **Never `reset` with it unexamined:** OpenOCD
0.12.0+dev-01523 crashed there on the board, a segmentation fault in
`riscv_assert_reset`.

## 3. Latency

```sh
tools/fpga_run.py sw/edf/build-fpga/LatencyEDFW.elf
```

The simulation gives a mean of 23.0 cycles.

## 4. The scheduler

```sh
tools/fpga_run.py sw/edf/build-fpga/CheckEDFW.elf --seconds 2 --dump CheckTasks 24 \
    --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
    --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py
```

Then the same for `CheckEDFWL` and `CheckTBSWL`. For `CheckOverrunW` and
`CheckBudgetW`, the commands are at the top of `sw/edf/CheckOverrun.c` and
`CheckBudget.c`: replace `tb-edf ... --cycles N` with `tools/fpga_run.py ... --seconds
1`. All must pass as they do in the simulation.

## 5. The watchdog

The endurance test, an hour:

```sh
tools/fpga_run.py sw/edf/build-fpga/SoakEDF.elf --seconds 3600 --symbol SoakMarker \
    --symbol SoakSeconds --symbol SoakReason --symbol SoakScratch --symbol SoakLate \
    --symbol SoakOverruns --symbol SoakStalled --symbol SoakMemory --symbol SoakUnarmed \
    --symbol SoakSecond --dump SoakActivity 8 | tools/check_soak.py --seconds 3600
```

The two resets: `SoakEDFHang.elf`, then `SoakEDFForce.elf`, with the same symbols,
`--seconds 2` and `tools/check_soak.py --reset timer`, then `--reset force`. Their
second is the simulation's, 4,000 ticks, so they take a fraction of a second here
too.

The simulation cannot check three things; check them here:

- **The pause.** Run `SoakEDF.elf` for 5 s, halt the core for 10 s, then let it run
  again:

  ```sh
  $OSS_CAD/bin/openocd -f fpga/ulx3s/ulx3s.cfg -c init -c "reset halt" \
      -c "mww 0x20000000 0 16384" \
      -c "load_image sw/edf/build-fpga/SoakEDF.elf" -c "resume 0x20000000" \
      -c "sleep 5000" -c halt -c "sleep 10000" -c resume -c "sleep 5000" -c halt \
      -c "mdw $(riscv64-elf-nm sw/edf/build-fpga/SoakEDF.elf | awk '/ SoakMarker$/ {print "0x" $1}')" \
      -c shutdown
  ```

  The marker must still be 0x50414B53. With the pause broken, the watchdog fires
  during the 10 s and the marker reads 0x54535352.
- **The debugger's reset.** After a run that armed the watchdog, `tools/fpga_run.py`
  with any image must not be reset by it: its `reset halt` resets the watchdog too.
- **OpenOCD after a watchdog reset.** It may print that the hart was reset
  unexpectedly. The run must still read `SoakReason`. If the core stays halted at its
  reset vector instead, OpenOCD left `resethaltreq` set: record it with the results.

## 6. The console and Escapement Forth

`tools/fpga_run.py` halts the core at the end, so load the Forth with OpenOCD alone
and leave it running. Clear the SRAM first, as below: `load_image` does not clear
`.bss`, and when the flash holds an image the boot ROM has started it before OpenOCD
connects, so the SRAM is not clear even just after `make -C fpga prog`. Loaded over
the variables of the Forth started from the flash, the Forth did not answer (on the
board, 2026-12-17).

```sh
make -C sw/forth
$OSS_CAD/bin/openocd -f fpga/ulx3s/ulx3s.cfg -c init -c "reset halt" \
    -c "mww 0x20000000 0 16384" \
    -c "load_image sw/forth/build/forth.elf" -c "resume 0x20000000" -c shutdown
```

The Forth's words run in U-mode ([docs/umode.md](../docs/umode.md)); `make -C
sw/forth machine` builds the M-mode one into `build-m/`, to tell a fault of U-mode
from one of the board.

The FT231X stays in OpenOCD's bit-bang mode once OpenOCD lets it go: the port then
echoes each byte with bits 0, 1 and 3 set. Put it back to serial, which does not
stop the core, then open the board's serial port at 115,200 baud
([README.md](README.md), "The console"):

```sh
$OSS_CAD/bin/openFPGALoader -b ulx3s --detect
```

| Type | Expect |
|---|---|
| `1 2 + .` | `3 ok` |
| `33554432 dup output high` | led 1, GPIO 25, lights |
| `pins .` | 33554432; 33555456 with FIRE1, GPIO 10, held |
| `33554432 toggle` | led 1 goes out |

The web page of escapement-forth takes the same console. Close the terminal, open
<https://beber007.github.io/escapement-forth/> in Chrome or Edge, click "Connect a
Pico" and choose the ULX3S:

| Do | Expect |
|---|---|
| type `1 2 + .` | `3 ok` |
| type the tour's first step, "Type these lines" | GP15 blinks in the page, and led 5 with it; `blink` in the table of slots |
| look at the timeline | `blink` every 100 ms |
| `: slow 300 spend ;` then `' slow 1 every` | `slow` in red in the table, cut near 100 us, and in the timeline each millisecond |
| `overruns . dropped .` | `0 0` |

On 2026-12-22 the page showed the console, the pins, the slots and the timeline of the
Forth loaded so, on a bitstream without led 5: `tk` ran 500 times in 500 ms under the
page's requests, with no overrun and nothing dropped. On 2026-12-23, four words on three
periods while `words` printed: the text unchanged and no event lost but the first, which
stands for what ran before the trace. The same day, on a bitstream with leds 5 and 6,
the page's checks passed again, 300 runs in 300 ms in the timeline; leds 5 and 6 were
seen to blink, each driven by a word of its own on GP15 and GP20.

Then the faults, with a build that has the words `CRASH` and `HANG`: `make -C
sw/forth UEXTRA=-DCHECK_FAULTS`, loaded the same way. Type the lines
`tools/check_forth.py --faults` types:

| Type | Expect |
|---|---|
| `536871168 crash` | the console prints a fault, cause 7, and goes on, its stacks emptied |
| `: bad 536871168 crash ;` then `' bad 1 every` | the word is stopped in its slot |
| `: stuck hang ;` then `' stuck 10 every` | the console prints that a slot's task spent half its period |
| `slots` | both words shown failed |
| `overruns . dropped .` | `0 0` |

## 7. I2C

With a Grove hub on J1 ([README.md](README.md), "The I2C buses"), load
`sw/edf/build-fpga/I2cCheck.elf`. It must find the devices actually on the bus.

Then type Escapement Forth's examples at its console, as `tools/check_forth.py` does
in the simulation:

| Devices | Type | Expect |
|---|---|---|
| a SHT4x | `i2c.fs` and `sht4x.fs` (`--i2c`) | the room's temperature and humidity |
| an ADXL345 | `i2c.fs` and `adxl345.fs` (`--accel`) | about 1,000 mg on the axis that points up |
| both and the display | `i2c.fs`, `hub.fs` and `oled.fs` (`--display`) | both shown on the display |

`hub.fs` serves the bus every 10 ms on every chip since escapement-forth's pull
request #64.

## 8. The PMP, U-mode and the bus's errors

**The PMP.** Load `sw/edf/build-fpga/PmpCheck.elf` and read `--dump Results 3` after
a second: `0x504D5043`, 6 faults, 0. It traps a load and a store in a guarded block,
alone and behind a store to the bus, as Escapement's stack guard would.

**U-mode.** `UmodeCheck.elf` and `UpmpCheck.elf`, each read with `--dump Results 4`
after a second and given to `tools/check_umode.py`, must pass as in the simulation:
the core's side of U-mode, then what U-mode may reach behind the PMP as the Forth
sets it, with a load and a store at 0x40071000, where no peripheral answers, faulting
(cause 5, then 7). `UpmpCheck` ends with 14 traps and 0x600dcafe read back.

**The debugger across a KEEP `mret`**, which only the board can check:

1. Load the Forth, then find the `mret` that launches a U-mode task, the one after
   `csrsi 0xbcc, 2` in `UserEnter` (`riscv64-elf-objdump -d
   sw/forth/build/forth.elf`).
2. Set a hardware breakpoint there with OpenOCD (`bp ADDRESS 2 hw`), without a reset,
   and resume.
3. When it stops, remove the breakpoint (`rbp`) and `step` once. With the breakpoint
   still set, the step stops on the same `mret` again, `dcsr`'s cause 2.
4. The pc must be the entry of a slot's task or of the console, and `dcsr`'s PRV 0,
   U-mode.
5. Resume: the console must still answer `1 2 + .` and `overruns .` print 0.
6. Halt the core for a few seconds while a slot's word runs, and resume: the word
   must not be cut by its budget for the time it was halted.

**The time stops with the core** ([docs/edf.md](../docs/edf.md), "The unit"). With
`' tk 1 every` running:

```sh
$OSS_CAD/bin/openocd -f fpga/ulx3s/ulx3s.cfg -c "riscv expose_csrs 3009,3016,3022" \
    -c init -c halt -c 'echo "[reg csr3009] [reg csr3022] [reg csr3016]"' -c "sleep 2000" \
    -c 'echo "[reg csr3009] [reg csr3022] [reg csr3016]"' -c resume -c shutdown
```

`EDFTIME` (csr3009) and `EDFPHASE` (csr3022) must not move over the 2 s, `EDFOVR`
(csr3016) must stay 0, and `overruns .` must not grow, for a halt of 0 ms or 10 s and
for an `init` alone. On the first board, 100 single steps took 368 cycles of the
time.

## 9. Escapement's port

```sh
make -C sw/edf port
```

**One core.** Load `sw/edf/build-port/LatencyPico2.elf` as in step 3: the simulation
gives a mean of 460.0 cycles. `IPCPico2.elf`, read with `--dump Results 10` after
5 s, must pass the criteria of Escapement's `tools/pico2_check.py`
([README.md](README.md), "Escapement's port").

**The pins.** `TaskLEDPico2.elf` drives leds 1 to 3, GPIO 25, 2 and 3, once every 10,
20 and 60 ms, and led 4, the probe, GPIO 4, at 500 Hz: too fast to see. On gp[2] to
gp[5] a logic analyser should find the periods the simulation gives.

**Two cores.** The images of the two cores launch core 1 through the SoC's ROM.
`FIFOCoresPico2.elf`, read with `--dump Results 18` after 3 s, and `LitmusPico2.elf`,
with `--dump Results 33` after 20 s, must pass the same criteria;
`tools/check_litmus.py --rounds 100000` reads the second as the board check of
Escapement does. `FourSlotCoresPico2.elf` and `ThreeSlotCoresPico2.elf` overrun at
18.75 MHz as at 12.5 ([README.md](README.md), "Escapement's port") and are not run.

**The UART.** `UARTEchoPico2.elf` and `UARTSendersPico2.elf` use the PL011 as on the
Pico 2, set for a 12 MHz clock: open the serial port at 180,000 baud at 18.75 MHz,
not 115,200. Escapement's `tools/pico2_uart.py` holds them to the criteria
`tools/check_uart.py` applies in the simulation, but loads through a Debug Probe. On
the ULX3S, load each as the Forth above, give the FT231X back with `openFPGALoader -b
ulx3s --detect`, then hold the port to the same criteria. Its overrun check halts the
core while bytes come, which takes the FT231X from the port: it cannot run here.

**The soft kernel.** `make -C sw/edf port PORT_KERNEL=SOFT` builds the same images on
Escapement's soft kernel into `sw/edf/build-port-soft/`; they load the same way.

## 10. The pins: interrupts, PWM and SPI

The expected results are the simulation's (README.md, "The pins"); the board gave them
on 2026-12-17 and 2026-12-25 ([docs/results.md](../docs/results.md#on-the-board)). The
three images carry their own trap handler and print a line on the console; `--dump
Results` reads the same from the SRAM.

**The pins' interrupts.** `GpioCheck.elf` drives GPIO 2, which lights led 2 a few times,
then waits 3 s for FIRE1:

```sh
tools/fpga_run.py sw/edf/build-fpga/GpioCheck.elf --seconds 5 --dump Results 4
```

Press FIRE1 once or twice in the first 3 s. Results must read `0x4750494F`, 13 plus
the button's interrupts, 0, and the button's interrupts again: 2 or more for each
press, since nothing debounces it. Without a press it reads 13, 0 and 0. A count that never stops
growing with no finger on the button is a pin that floats: check the lpf's pull-down.

**The PWM.** `PwmCheck.elf` leaves led 1 dim, a tenth of the time on, where
`33554432 dup output high` at the Forth's console lights it full:

```sh
tools/fpga_run.py sw/edf/build-fpga/PwmCheck.elf --seconds 1 --dump Results 7
```

Results: `0x50574D20`, 8 wraps or more, 0, then 6,000 cycles within 12 for six
periods and the shares 250, 750 and 250 thousandths, each within 30. A logic analyser
on gp[2] of J1 should find 18.75 kHz, 5.3 us high. The slice runs on while the core is
halted: the led stays dim until the next reset.

**An edge that releases a task.** `DeviceTask.elf` and `DeviceTaskW.elf`, nothing to
press:

```sh
tools/fpga_run.py sw/edf/build-fpga/DeviceTaskW.elf --seconds 1 --dump Results 6
```

Results: `0x44455654`, 20 edges, 20 instances, 0, then the least and the most latency,
both 64 cycles (84 for `DeviceTask.elf`).

**SPI0.** `SpiCheck.elf`, first with nothing on J1, then with a jumper across gp[6] and
gn[6], the data out to the data in (they should be the two pins of one column: check
the silkscreen first, and that the jumper touches neither 3.3 V nor GND):

```sh
tools/fpga_run.py sw/edf/build-fpga/SpiCheck.elf --seconds 1 --dump Results 6
```

Without the jumper: `0x53504930`, 8, 0, `0xffffffff`, `0xffff`, 0. With it:
`0x53504930`, 8, 0, `0x9f000000`, `0x9f00`, 2, the last of them after two frames at
9.375 MHz, a bit every two cycles: if only that check fails (bit 8 of the third word),
the jumper or the pins are too slow for it, and the next rate down is the limit to
note. On gp[7] a logic analyser should find the clock, on gn[7] the select, low over
the four bytes of mode 3 and for the one frame of mode 0.

**From the Forth's console**, in U-mode (step 6 loads it). The PWM on led 1, GPIO 25,
slice 4's channel B, as on a Pico 2 but for the divider, 8 here for a count a cycle:

```forth
$40020000 constant resets
$10000 resets $3000 + !
$400a8050 constant slice
$80 slice 4 + !   999 slice $10 + !
100 16 lshift slice $c + !
4 $400280cc !   1 slice !
```

led 1 is dim; `500 16 lshift slice $c + !` makes it half as bright as full, `0 slice !`
stops it where the counter is, `5 $400280cc !` gives the pin back to SIO. A button's
edges, polled: `$40028234 @ .` prints 286331136 ($11111100, the six buttons low) with
nothing pressed since `-1 $40028234 !`, and 286334208 ($11111d00) after FIRE1 was
pressed and let go, however briefly. SPI0, looped inside, then on its lines:

```forth
$40000 resets $3000 + !
2 $40080010 !   7 $40080000 !   3 $40080004 !
$a5 $40080008 !   $40080008 @ .
2 $40080004 !
$a5 $40080008 !   $40080008 @ .
```

The first prints 165; the second 165 with the jumper, 255 without.

## 11. The flash and the SDRAM

The board's flash holds its bitstreams below 0x400000: nothing here writes there.
`MemCheck` and `FlashWrite` program the flash through the QMI's direct mode
([README.md](README.md), "Booting from the flash").

**Both memories.** `MemCheck.elf` reads the flash's ID, compares the XIP with the
direct mode, erases and programs a sector at 0xfd0000 and erases it again, then
writes and reads 2,047 words of the SDRAM spread over its 32 MiB:

```sh
make -C sw/edf fpga
tools/fpga_run.py sw/edf/build-fpga/MemCheck.elf --seconds 3 --symbol FlashId \
    --symbol SdramWords --symbol Errors --symbol Done
```

FlashId must read 10313752 (0x9d6018, the IS25LP128), SdramWords 2047, Errors 0,
Done 1. `MemAll.elf`, the same with every word, goes over all 8,388,608 of them in
6 s: run it with `--seconds 20`.

**Both cores.** `MemDual.elf` launches core 1, and for 10 s both write and read the
SDRAM at once, each evicting the other's lines and both writing the same lines:

```sh
tools/fpga_run.py sw/edf/build-fpga/MemDual.elf --seconds 12 --dump Results 7
```

Results: `0x4d445541`, then for each core its passes, 0 errors, and the other core's
words it read, thousands.

**Booting.** Write an image at 0x400000, load the bitstream again: the image runs
alone, without the debugger.

```sh
tools/mkflash.py sw/edf/build-fpga/MemCheck.elf memcheck.flash
make -C sw/edf fpga FLASH_IMAGE=$PWD/memcheck.flash
tools/fpga_run.py sw/edf/build-fpga/FlashWrite.elf --seconds 5 --symbol Written \
    --symbol Errors --symbol Done
make -C fpga prog
```

FlashWrite must give Errors 0 and Done 1; after `prog` the console prints MemCheck's
lines, ending with `done`. With FIRE1 held while the bitstream loads, the core starts
from the SRAM instead. `tools/fpga_run.py` still runs its own images with an image in
the flash: `LatencyEDFW` must give 23.0 and step 5 must pass. To take the image away,
write one of 0xff bytes the same way, or erase the sector from OpenOCD.

**The Forth's `SAVE`.** Load the Forth as in step 6, then:

| Type | Expect |
|---|---|
| `: hi 4242 . ;` then `save` | `ok` |
| `make -C fpga prog`, the Forth loaded again, then `hi` | `4242 ok` |
| `unsave`, then the bitstream and the Forth loaded again, then `hi` | `hi ?` |

Load the bitstream again before the Forth each time, and clear the SRAM as in step 6:
`load_image` does not clear `.bss`, and the kernel would find its slots taken.

## Afterwards

Record the results in [docs/results.md](../docs/results.md), "On the board", with the
date, the board's revision and the three commits `tools/fpga_run.py` printed.

To run at another clock, set `SOC_KHZ` and `TICK_US` ([README.md](README.md), "The
clock"), and build the bitstream and every image again. The figures in cycles should
not move.
