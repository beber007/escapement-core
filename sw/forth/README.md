# Escapement Forth on the SoC

[Escapement Forth](https://github.com/beber007/escapement-forth) built for the SoC
of `fpga/`: its sources as they are, over the kernel of `sw/edf` and the SoC's UART.
This directory holds only the platform, the part a Forth port must provide.

| File | |
|---|---|
| `platform_core.c` | the platform: the console on the UART, the time, the slots' tasks, the pins, and in U-mode the PMP and the faults |
| `forth_u.ld` | the linker script of the U-mode build: code and the kernel's data in the low 32 KiB of SRAM, the U-mode stack and the Forth's data in the high 32 KiB |
| `Makefile` | |

## Build

You need `riscv64-elf-gcc` and a checkout of escapement-forth at the commit
`../deps.mk` names, one whose `src/forth.h` lets a platform set the dictionary's
size.

```sh
make -C sw/forth                    # build/forth.elf: the words in U-mode
make -C sw/forth machine            # build-m/forth.elf: all in M-mode
make -C sw/forth FORTH=<dir>        # another checkout than ~/projects/escapement-forth
```

The build prints the size of each section. The dictionary is cut to fit 64 KiB: 384
words, 3,072 bytes of names, and 4,096 cells of code in M-mode, 3,584 in U-mode.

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
- **Time.** The kernel's tick must be a whole number of microseconds, 8 by default;
  `ForthNow` counts microseconds from the tick and its phase.
- **Budgets.** A word that runs past its budget is cut at NEXT, as on the Pico.
- **U-mode**, the default. The console and the slots' tasks run in U-mode; the PMP
  lets them write only the high half of the SRAM. A word that faults in a slot is
  stopped, its error `FORTH_STALLED`; at the console, the interpreter starts again
  with its stacks emptied, after a line that says the fault.
  A slot's task has a kernel budget too, half its period, which stops a word of C
  stuck there the same way.
  [docs/umode.md](../../docs/umode.md) has the design and its limits.
- **The pins.** `output`, `high`, `low`, `toggle` and `pins` reach SIO through a
  system call in U-mode.
- **I2C.** The Forth's own `i2c.fs`, `sht4x.fs`, `adxl345.fs`, `hub.fs` and `oled.fs`
  run unchanged on the SoC's I2C controllers
  ([fpga/README.md](../../fpga/README.md#the-i2c-buses)).

In M-mode a word of C that never reaches NEXT holds the core: there is no second
core here to restart the first, as on the Pico.
