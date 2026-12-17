#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Run an image of sw/edf on the SoC of fpga/, on a board, and print its results as
sim/rp2350's tb prints them, so that tools/check_edf.py reads them.

    tools/fpga_run.py sw/edf/build-fpga/LatencyEDFW.elf
    tools/fpga_run.py sw/edf/build-fpga/CheckEDFW.elf --seconds 2 --dump CheckTasks 24 \\
        --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \\
        --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py

The bitstream must be loaded first (make -C fpga prog). Through OpenOCD and the board's
configuration (fpga/BOARD/BOARD.cfg, --board, ulx3s by default), the core is reset and
halted, the image's .bss cleared (a reset keeps the SRAM), the image written, the core
resumed at 0x20000000 for --seconds, halted again, and the words asked for read. A RAM
image boot is asked through the watchdog's scratch registers, as on a Pico 2, so that a
reset by the watchdog starts this image again rather than the flash's (fpga/rom.S).
A latency image's Results, of 5 words, is always printed. At the SoC's 18.75 MHz, 13
million cycles, CheckEDF's two hyperperiods, take some 0.7 s.

It first prints on stderr the commits of this core and of the checkouts of Escapement
and of escapement-forth (ESCAPEMENT, FORTH), "+" after one with changes, so that a
figure of the board goes with them (sw/deps.mk pins the last two).
"""

import argparse
import os
import re
import struct
import subprocess
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
OSS_CAD = os.environ.get("OSS_CAD", os.path.expanduser("~/opt/oss-cad-suite-20261212"))
OPENOCD = os.environ.get("OPENOCD", os.path.join(OSS_CAD, "bin", "openocd"))
NM = os.environ.get("NM", "riscv64-elf-nm")
CHUNK = 256   # words a read_memory
WATCHDOG_SCRATCH2 = 0x400D8014
# A RAM image boot (pico-sdk, BOOT_TYPE_RAM_IMAGE), as Escapement's tools/pico2_check.py
# asks it of a Pico 2: scratch 2 and 3 the region, 4 the magic, 5 its complement, 6 the
# type, 7 the magic again. The SoC's ROM checks 4, 6 and 7 and starts at scratch 2.
RAM_IMAGE_BOOT = [0x20000000, 0x10000, 0xB007C0D3, 0xFFFFFFFE, 3, 0xB007C0D3]
CHECKOUTS = (
    ("escapement-core", ROOT),
    ("Escapement", os.environ.get("ESCAPEMENT", os.path.expanduser("~/projects/escapement"))),
    ("escapement-forth", os.environ.get("FORTH",
                                        os.path.expanduser("~/projects/escapement-forth"))))


def commit(path):
    """The checkout's commit, + if its tracked files have changes, or ? if none."""
    head = subprocess.run(["git", "-C", path, "describe", "--tags", "--always"],
                          capture_output=True, text=True)
    if head.returncode:
        return "?"
    clean = subprocess.run(["git", "-C", path, "diff", "--quiet", "HEAD", "--"]).returncode == 0
    return head.stdout.strip() + ("" if clean else "+")


def symbols(elf):
    """The image's symbols, as addresses, and the sizes of those that have one."""
    out = subprocess.run([NM, "-S", elf], capture_output=True, text=True, check=True).stdout
    table, sizes = {}, {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 4:
            table[parts[3]] = int(parts[0], 16)
            sizes[parts[3]] = int(parts[1], 16)
        elif len(parts) == 3:
            table[parts[2]] = int(parts[0], 16)
    return table, sizes


def unloaded(elf):
    """The parts of the image's segments that load_image leaves as they were: past each
    segment's bytes in the file, up to its size in memory (.bss). _start does not clear
    them, and a reset keeps the SRAM, so they would hold the run before's values."""
    with open(elf, "rb") as f:
        data = f.read()
    phoff, = struct.unpack_from("<I", data, 28)
    phnum, = struct.unpack_from("<H", data, 44)
    spans = []
    for i in range(phnum):
        kind, _, _, paddr, filesz, memsz = struct.unpack_from("<6I", data, phoff + 32 * i)
        if kind == 1 and memsz > filesz and paddr >> 24 not in (0x11, 0x12):   # not the SDRAM's
            start = paddr + filesz
            end = paddr + memsz
            spans.append((start & ~3, (end + 3) & ~3))
    return spans


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("elf")
    ap.add_argument("--board", default="ulx3s")
    ap.add_argument("--seconds", type=float, default=2.0)
    ap.add_argument("--symbol", action="append", default=[])
    ap.add_argument("--dump", nargs=2, action="append", default=[], metavar=("NAME", "WORDS"))
    args = ap.parse_args()
    sys.stderr.write("versions: " + ", ".join(f"{name} {commit(path)}"
                                             for name, path in CHECKOUTS) + "\n")

    cfg = os.path.join(ROOT, "fpga", args.board, args.board + ".cfg")
    if not os.path.isfile(cfg):
        sys.exit(f"fpga_run.py: no {cfg}")
    table, sizes = symbols(args.elf)
    reads = []   # (label, address, words)
    for name in args.symbol:
        if name not in table:
            sys.exit(f"fpga_run.py: no symbol {name}")
        reads.append((f"symbol {name}", table[name], 1))
    for name, words in args.dump:
        if name not in table:
            sys.exit(f"fpga_run.py: no symbol {name}")
        words = int(words, 0)
        for start in range(0, words, CHUNK):
            n = min(CHUNK, words - start)
            reads.append((f"dump {name} {start}", table[name] + 4 * start, n))
    # Results of 5 words is a latency image's; a check's Results is read with --dump.
    if "Results" in table and sizes.get("Results") == 20:
        reads.append(("results", table["Results"], 5))

    clear = [f"mww 0x{start:08x} 0 {(end - start) // 4}" for start, end in unloaded(args.elf)]
    boot = [f"mww 0x{WATCHDOG_SCRATCH2 + 4 * i:08x} 0x{w:08x}"
            for i, w in enumerate(RAM_IMAGE_BOOT)]
    commands = ["init", "reset halt"] + boot + clear + [f"load_image {args.elf}",
                "resume 0x20000000",
                f"sleep {int(args.seconds * 1000)}", "halt"]
    for label, address, words in reads:
        commands.append(f'echo "R {label} [read_memory 0x{address:08x} 32 {words}]"')
    commands.append("shutdown")
    run = subprocess.run([OPENOCD, "-f", cfg] + sum((["-c", c] for c in commands), []),
                         capture_output=True, text=True)
    lines = [l for l in (run.stdout + run.stderr).splitlines() if l.startswith("R ")]
    if len(lines) != len(reads):
        sys.stderr.write(run.stdout + run.stderr)
        sys.exit(f"fpga_run.py: OpenOCD gave {len(lines)} of {len(reads)} reads")

    for line in lines:
        m = re.match(r"R (symbol (\S+)|dump (\S+) (\d+)|results) (.*)", line)
        values = [int(v, 0) for v in m.group(5).split()]
        if m.group(2):
            print(f"{m.group(2)}: {values[0]}")
        elif m.group(3):
            for k, v in enumerate(values):
                print(f"dump {m.group(3)} {int(m.group(4)) + k} 0x{v:08x}")
        else:
            count, total, low, high, last = values
            text = f"Results: Count {count}, Sum {total}, Min {low}, Max {high}, Last {last}"
            if count > 10:
                text += f", mean {total / (count - 10):.1f} over the {count - 10} after the first ten"
            print(text)


if __name__ == "__main__":
    main()
