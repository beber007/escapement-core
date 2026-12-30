# Escapement Forth on the SoC

[Escapement Forth](https://github.com/beber007/escapement-forth) built for the SoC
of `fpga/`: its sources as they are, over Escapement's kernel on Xh3edf
(`KERNEL=XH3EDF`) and the SoC's UART. This directory holds only the platform, the part
a Forth port must provide.

| File | |
|---|---|
| `platform_core.c` | the platform: the console on the UART, the time, the slots' tasks, the pins, and in U-mode what it may write and the faults |
| `forth_u.ld` | the linker script of the U-mode build: code, the kernel's data and the M-mode stack at the bottom of the SRAM, the U-mode stack and what the Forth keeps in the SRAM in its last 8 or 32 KiB, the rest in the SDRAM |
| `Makefile` | |

## Build

You need `riscv64-elf-gcc` and checkouts of Escapement and of escapement-forth at the
commits `../deps.mk` names: an Escapement whose kernel on Xh3edf takes `UMODE=1`, and an
escapement-forth whose `src/forth.h` lets a platform set the dictionary's size and place
its arrays (`FORTH_KEEP_FAR`, `FORTH_KEEP_WORDS`).

```sh
make -C sw/forth                    # build/forth.elf: the words in U-mode
make -C sw/forth machine            # build-m/forth.elf: all in M-mode
make -C sw/forth FORTH=<dir>        # another checkout than ~/projects/escapement-forth
make -C sw/forth ESCAPEMENT=<dir>   # another than ~/projects/escapement
```

The build prints the size of each section.

## Memory

In U-mode the Forth's data lies in the SDRAM, behind its cache
([fpga/README.md](../../fpga/README.md#the-sdram)), at the Pico's sizes: 1,024 words,
16,384 cells of code, 8 KiB of names. The SRAM keeps the code, the kernel, the U-mode
stack and the Forth's few globals. PMP region 3 opens the flash's XIP, the SDRAM and
the peripherals to U-mode ([docs/umode.md](../../docs/umode.md)). `SDRAM=` chooses the
split:

| `SDRAM=` | In the SDRAM | Words | Cells of code | 100,000 turns of `DO LOOP` |
|---|---|---:|---:|---:|
| `all`, the default | the dictionary, the code, the names, the contexts | 1,024 | 16,384 | 0.707 s |
| `words` | the dictionary, the names, the PAD, the control stack | 1,024 | 3,584 | 0.664 s |
| `far` | the names, the PAD, the control stack | 384 | 3,584 | 0.664 s |

All in the SRAM, as before the SDRAM, the loop took 0.659 s; without the cache, 0.732 s
with `words` and 1.487 s with `all` (on the board, 2026-12-17). The M-mode build keeps
all in the SRAM, cut to 384 words and 4,096 cells of code.

**`SAVE`** keeps the dictionary in the flash's last 128 KiB, from 0xfe0000, and a
cold start reloads it, as on the Pico. It writes through the QMI's direct mode, its
header last, so that a reset meanwhile leaves the store empty, and reads the store
back to check it; `UNSAVE` empties it. The build's sum, `ForthBuild`, is that of the
image's code: a store from another build is not loaded.

A saved word named `boot` runs at a cold start, as on the Pico, unless a Ctrl-C comes
within 2 s. With the Forth's image in the flash (`tools/mkflash.py`,
[fpga/README.md](../../fpga/README.md#booting-from-the-flash)) and the bitstream there
too, the board then runs its words from power-on, with nothing loaded over USB. On
2026-12-17, `i2c.fs`, `hub.fs` and `oled.fs` on I2C0, with a `boot` that attaches their
three words, showed the Grove hub's values on its display after the board was
unplugged and plugged in again.

## Run

On the simulated SoC, with the keyboard as the console (Ctrl-] quits):

```sh
make -C fpga sim
fpga/build-sim/soc_sim sw/forth/build/forth.elf --console --cycles 4000000000
```

The simulation runs some 32,000 cycles a second, several hundred times slower than
the board: type slowly. On the board, OpenOCD loads the image and leaves it running
([fpga/BOARD-CHECKS.md](../../fpga/BOARD-CHECKS.md), step 6).

`tools/check_forth.py` types a session and checks the answers
([tools/README.md](../../tools/README.md)).

## How it runs

- **One core.** The console is the idle loop. The Forth's slots are periodic tasks,
  one per period, which preempt it.
- **Time.** The kernel's tick is of 150 cycles, 8 us at the 18.75 MHz of
  `fpga/clock.mk`; the build stops at another. `ForthNow` counts
  microseconds from the tick and its phase.
- **Budgets.** A word that runs past its budget is cut at NEXT, as on the Pico.
- **U-mode**, the default. The console and the slots' tasks run in U-mode; the PMP
  lets them write only the SRAM's last 8 KiB (32 with `SDRAM=words` or `far`). A
  word that faults in a slot is stopped, its error `FORTH_STALLED`; at the console,
  the interpreter starts again with its stacks emptied, after a line that says the
  fault.
  A slot's task has a kernel budget too, half its period, which stops a word of C
  stuck there the same way.
  [docs/umode.md](../../docs/umode.md) has the design and its limits.
- **The pins.** `output`, `high`, `low`, `toggle` and `pins` reach SIO through a
  system call in U-mode.
- **The web page.** escapement-forth's page, in Chrome or Edge, takes this console over
  the board's USB port, as it takes a Pico's ("Connect a Pico"). The console answers the
  page's requests as the Pico's does: the pins driven, the table of slots, and the trace
  of the slots' tasks and of the console's lines, for the timeline. Here one core runs
  all: the console sends the trace, so that it waits while a word of C runs. A trace too
  long for its 128 events loses some of the slots', and the page is told where.
  Over Bluetooth ([esp32/](../../esp32/README.md)), the page asks for the pins only as it
  connects: the console sends them as they change, with the trace, while GPIO 9 says that a
  page is there. As a page comes or leaves, the trace stops, but a line half typed stays,
  as on the Pico W: the next page's first line joins it. A page that leaves as `SAVE`
  erases may leave its asking too: the trace then goes on for 5 s at most. A word must not
  drive GPIO 9.
- **Events.** `make -C sw/forth machine MEXTRA=-DFORTH_EVENTS` adds escapement-forth's
  `EVENT`, `SIGNAL` and `AFTER`: four words run on an event, each a task of the kernel's
  released by its event. The kernel runs such tasks in M-mode alone, so the U-mode build
  refuses the option. The code space is then of 3,584 cells, not 4,096.
- **I2C.** The Forth's own `i2c.fs`, `sht4x.fs`, `adxl345.fs`, `hub.fs` and `oled.fs`
  run unchanged on the SoC's I2C controllers
  ([fpga/README.md](../../fpga/README.md#the-i2c-buses)).

In M-mode a word of C that never reaches NEXT holds the core: there is no second
core here to restart the first, as on the Pico.
