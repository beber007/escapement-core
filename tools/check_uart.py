#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Run Escapement's two UART examples, its RISC-V port built for the SoC (make -C sw/edf
port), on fpga/build-sim/soc_sim, and hold them to the criteria of Escapement's
tools/pico2_uart.py, which runs them on the Pico 2:

- UARTEchoPico2 must send back the suite's line, every byte value, and 64 lines sent one
  on the heels of the other, each byte once and in order, with no overrun counted. The
  board check's second part, the core halted while 64 bytes come, needs the debugger,
  and is left out;
- UARTSendersPico2 runs 2 s: every line on the port must be whole, and the lines its
  two tasks queued must lie between those on the port and those plus what may still
  wait to go out: the 4 buffers, and the 33 bytes of the transmit FIFO and its shift
  register, 5 lines at most, the driver freeing a buffer once its bytes are in the
  FIFO. The board check reads the port after the counts, and needs no such margin.

    tools/check_uart.py [SOC_SIM] [--only echo|senders]

The port's driver sets the PL011 for 115,200 baud from the RP2350's 12 MHz peripheral
clock; at the SoC's clock (fpga/clock.mk, SOC_KHZ) the line runs that much faster,
180,000 baud at 18.75 MHz, which the simulation follows from IBRD and FBRD.
"""

import argparse
import os
import re
import subprocess
import sys
import tempfile

from soc_clock import soc_khz

CORE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT = os.path.join(CORE, "sw", "edf", "build-port")
SECOND = soc_khz() * 1000
BAUD = 115_200 * SECOND // 12_000_000


def run(sim, image, cycles, words, data=None):
    args = [sim, os.path.join(PORT, image + ".elf"), "--cycles", str(cycles),
            "--instances", "0xffffffff", "--dump", "Results", str(words)]
    with tempfile.NamedTemporaryFile() as f:
        if data is not None:
            f.write(data)
            f.flush()
            # The driver is set up within a few ms; a byte before would come at the
            # reset's baud rate.
            args += ["--input", f.name, "--input-after", str(SECOND // 20)]
        # soc_sim fails when it runs out of cycles before the instances it was asked for,
        # which an image without Results' counts always does.
        out = subprocess.run(args, capture_output=True).stdout
    dumps = [int(m.group(1), 16) for m in re.finditer(rb"dump Results \d+ (0x[0-9a-f]+)", out)]
    end = re.search(rb"\d+ cycles\n", out)
    port = out[:end.start()] if end else out
    return port, dumps


def echo(sim):
    message = (b"escapement\n" + bytes(range(256))
               + b"".join(b"line %04d of the echo\n" % i for i in range(64)))
    # 10 bits a byte at BAUD, and the start's wait.
    cycles = SECOND // 20 + len(message) * 10 * SECOND // BAUD + SECOND // 50
    back, r = run(sim, "UARTEchoPico2", cycles, 1, message)
    first = next((i for i in range(min(len(back), len(message)))
                  if back[i] != message[i]), None)
    return [(back == message, f"{len(message)} bytes sent, {len(back)} back"
             + ("" if back == message else f", differing from byte {first}: "
                f"{back[first or 0:(first or 0) + 40]!r}")),
            (len(r) == 1 and r[0] == 0, f"overruns {r[0] if r else '?'}")]


def senders(sim, seconds=2):
    port, r = run(sim, "UARTSendersPico2", seconds * SECOND, 4)
    if len(r) < 4 or r[0] != 0x55534E44:
        return [(False, f"Results not read back: {r}")]
    lines = port.split(b"\n")[:-1]
    bad = [line for line in lines if line not in (b"a" * 15, b"b" * 7)]
    queued = r[1] + r[2]
    return [(r[1] > 10 and r[2] > 10,
             f"{r[1]} lines of a and {r[2]} of b queued in {seconds} s, "
             f"{r[3]} instances without a buffer"),
            (not bad, f"{lines.count(b'a' * 15)} lines of a and {lines.count(b'b' * 7)} of b "
                      f"whole on the port, {len(bad)} not: {bad[:3]}"),
            (len(lines) <= queued <= len(lines) + 4 + 5,
             f"{len(lines)} lines on the port, {queued} queued")]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("sim", nargs="?",
                    default=os.path.join(CORE, "fpga", "build-sim", "soc_sim"))
    ap.add_argument("--only", choices=["echo", "senders"], action="append")
    args = ap.parse_args()
    failed = False
    for name, test in [("echo", echo), ("senders", senders)]:
        if args.only and name not in args.only:
            continue
        for ok, text in test(args.sim):
            print(f"{name}: {'ok' if ok else 'FAIL'}: {text}")
            failed |= not ok
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
