#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check Escapement Forth on the SoC, simulated (sw/forth, fpga/soc_sim.cpp).

    tools/check_forth.py [SOC_SIM [ELF]]

Types a session at the console through the UART and checks what comes back:

- the interpreter: arithmetic, a word defined and run;
- a word bound with EVERY to the task of 1 ms runs at each of its releases: about 50
  times in 50 ms of MS, which the slots' task preempts;
- a word that SPENDs 300 us on trial, whose budget is a tenth of 1 ms, is cut at each
  run and counted over its budget, and the other word keeps its rhythm;
- no overrun, no byte the slots printed dropped.

The SoC runs at about 32,000 cycles a second simulated: this takes some ten minutes.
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


def main():
    sim = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "fpga/build-sim/soc_sim")
    elf = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "sw/forth/build/forth.elf")
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as f:
        f.write("".join(line + "\r" for line in SESSION))
        script = f.name
    try:
        run = subprocess.run([sim, elf, "--input", script, "--cycles", str(CYCLES)],
                             capture_output=True, text=True, timeout=3600)
    finally:
        os.unlink(script)
    out = run.stdout.replace("\r", "")
    print(out, end="")
    errors = []

    def expect(pattern, what):
        m = re.search(pattern, out, re.M)
        if not m:
            errors.append(f"{what}: no line matches {pattern!r}")
        return m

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
