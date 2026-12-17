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
and leave it running. Do it just after `make -C fpga prog`, while the SRAM is still
clear: `load_image` does not clear `.bss`.

```sh
make -C sw/forth
$OSS_CAD/bin/openocd -f fpga/ulx3s/ulx3s.cfg -c init -c "reset halt" \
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
| `pins .` | 33555456; 33556480 with FIRE1, GPIO 10, held |
| `33554432 toggle` | led 1 goes out |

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
   `csrsi MWINDOWS, 2` in `ulaunch` (`riscv64-elf-objdump -d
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

## Afterwards

Record the results in [docs/results.md](../docs/results.md), "On the board", with the
date, the board's revision and the three commits `tools/fpga_run.py` printed.

To run at another clock, set `SOC_KHZ` and `TICK_US` ([README.md](README.md), "The
clock"), and build the bitstream and every image again. The figures in cycles should
not move.
