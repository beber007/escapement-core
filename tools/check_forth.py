#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check Escapement Forth on the SoC, simulated (sw/forth, fpga/soc_sim.cpp).

    tools/check_forth.py [--i2c] [SOC_SIM [ELF]]

Types a session at the console through the UART and checks what comes back:

- the interpreter: arithmetic, a word defined and run;
- a word bound with EVERY to the task of 1 ms runs at each of its releases: about 50
  times in 50 ms of MS, which the slots' task preempts;
- a word that SPENDs 300 us on trial, whose budget is a tenth of 1 ms, is cut at each
  run and counted over its budget, and the other word keeps its rhythm;
- no overrun, no byte the slots printed dropped.

With --i2c, the session is instead Escapement Forth's own examples, typed as they
are: i2c.fs, a scan of each port, then sht4x.fs, whose word reads the SHT4x on I2C1
every 100 ms and prints its measure every second. The SoC's I2C controllers have the
RP2350's registers (fpga/soc_i2c.v), and soc_sim puts the bench's devices on the buses:
the scans must find $3C, $44 and $53, and the measures read 21.5 C and about 45 %,
none bad. FORTH gives the checkout of escapement-forth (~/projects/escapement-forth).

The SoC runs at about 32,000 cycles a second simulated: this takes some ten minutes,
twenty with --i2c.
"""

import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CYCLES = 16_000_000

SESSION = [
    "1 2 + .",
    ": sq dup * ;",
    "7 sq .",
    "variable n",
    ": tk 1 n +! ;",
    "' tk 1 every",
    "0 n ! 50 ms n @ .",
    ": slow 300 spend ;",
    "' slow 1 every",
    "0 n ! 50 ms n @ .",
    "slots",
    "overruns . dropped .",
]


FORTH = os.environ.get("FORTH", os.path.expanduser("~/projects/escapement-forth"))
I2C_CYCLES = 40_000_000


def run(sim, elf, lines, cycles):
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as f:
        f.write("".join(line + "\r" for line in lines))
        script = f.name
    try:
        result = subprocess.run([sim, elf, "--input", script, "--paced", "--cycles", str(cycles)],
                                capture_output=True, text=True, timeout=7200)
    finally:
        os.unlink(script)
    out = result.stdout.replace("\r", "")
    print(out, end="")
    return out


def example(name):
    with open(os.path.join(FORTH, "examples", name)) as f:
        return f.read().splitlines()


def check_i2c(out, errors, expect):
    for port in (0, 1):
        expect(rf"^{port} i2c-scan 3c 44 53 3 found$", f"the scan of I2C{port}")
    shows = re.findall(r"(-?\d+\.\d\d)C  (\d+\.\d\d)%  (\d+) bad$", out, re.M)
    if len(shows) < 2:
        errors.append(f"sht4x: {len(shows)} measures shown, not 2 or more")
    for t, h, bad in shows:
        # 21.50 C and 45 % in the device; sht4x.fs's integer arithmetic rounds down
        if not 21.45 <= float(t) <= 21.50 or not 44.5 <= float(h) <= 46 or bad != "0":
            errors.append(f"sht4x: {t} C, {h} %, {bad} bad; not 21.5 C, about 45 %, 0 bad")
    expect(r"^overruns \. dropped \. 0 0  ok$", "no overrun, nothing dropped")


def main():
    args = sys.argv[1:]
    i2c = "--i2c" in args
    args = [a for a in args if a != "--i2c"]
    sim = args[0] if len(args) > 0 else os.path.join(ROOT, "fpga/build-sim/soc_sim")
    elf = args[1] if len(args) > 1 else os.path.join(ROOT, "sw/forth/build/forth.elf")
    errors = []

    def expect(pattern, what):
        m = re.search(pattern, out, re.M)
        if not m:
            errors.append(f"{what}: no line matches {pattern!r}")
        return m

    if i2c:
        lines = example("i2c.fs") + ["0 i2c-scan", "1 i2c-scan"] + example("sht4x.fs") + \
                ["2500 ms", "overruns . dropped ."]
        out = run(sim, elf, lines, I2C_CYCLES)
        check_i2c(out, errors, expect)
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: i2c.fs and sht4x.fs, unchanged, on the SoC's I2C")
        return
    out = run(sim, elf, SESSION, CYCLES)

    expect(r"^Escapement Forth$", "the greeting")
    expect(r"^1 2 \+ \. 3  ok$", "arithmetic")
    expect(r"^7 sq \. 49  ok$", "a word defined")
    counts = re.findall(r"^0 n ! 50 ms n @ \. (\d+)  ok$", out, re.M)
    if len(counts) != 2:
        errors.append(f"the two counts of 50 ms: {len(counts)} found")
    else:
        for k, n in enumerate(map(int, counts)):
            if not 48 <= n <= 52:
                errors.append(f"count {k + 1}: tk ran {n} times in 50 ms, not about 50")
    slow = expect(r"^1 1000us slow trial runs (\d+) max (\d+) over (\d+)", "slow's entry")
    if slow:
        runs, longest, over = map(int, slow.groups())
        if over != runs or runs < 40:
            errors.append(f"slow: {over} of {runs} runs over its budget, not all of 40 or more")
        if longest > 130:
            errors.append(f"slow: a run of {longest} us, past its budget of 100 by more "
                          "than the check's step")
    final = expect(r"^overruns \. dropped \. (\d+) (\d+)  ok$", "overruns and dropped")
    if final and final.groups() != ("0", "0"):
        errors.append(f"overruns {final.group(1)}, dropped {final.group(2)}, not 0 and 0")
    if errors:
        for e in errors:
            print("error:", e)
        sys.exit(1)
    print("ok: the console, a word on the 1 ms task, one cut at its budget")


if __name__ == "__main__":
    main()
