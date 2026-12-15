#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check what Escapement's LitmusPico2 left, run on the SoC's two cores, as
fpga/build-sim/soc_sim prints it with --dump Results 33.

    --rounds N   each test ran at least N rounds (1000 by default; the board check of
                 Escapement, tools/pico2_check.py, wants 100,000, hours of simulation)

The criteria are pico2_check.py's on the Hazard3: the marker; no test ended in its weak
outcome; each met the other core within a cycle or two, its overlapping outcome seen at
least once; and Wait takes an odd number of cycles under 31 for 1 nop, and from 31 to
123 for 31.
"""

import argparse
import re
import sys

MARKER = 0x4C544D53
# name, weak outcome, overlapping outcome, indexed r0 * 2 + r1
TESTS = [("SB", 0, 3), ("SB+DMB", 0, 3), ("MP", 2, 1), ("MP+DMB", 2, 1),
         ("LB", 3, 0), ("LB+DMB", 3, 0)]
WORDS = 1 + 5 * len(TESTS) + 2


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--rounds", type=int, default=1000)
    args = ap.parse_args()

    r = {}
    for line in sys.stdin:
        m = re.match(r"dump Results (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            r[int(m.group(1))] = int(m.group(2), 16)
    if any(i not in r for i in range(WORDS)):
        sys.exit(f"check_litmus.py: not in the input: the {WORDS} words of Results")

    faults, summary = [], []
    if r[0] != MARKER:
        faults.append(f"the marker is 0x{r[0]:08x}: the rounds did not start")
    one, many = r[31], r[32]
    if not (one % 2 == 1 and one < 31 and 31 <= many < 31 * 4):
        faults.append(f"Wait: 1 nop takes {one} cycles, 31 take {many}")
    for i, (name, weak, overlap) in enumerate(TESTS):
        rounds, outcome = r[1 + 5 * i], [r[2 + 5 * i + k] for k in range(4)]
        summary.append(f"{name} {rounds} rounds, {outcome[overlap]} overlapping")
        if rounds < args.rounds:
            faults.append(f"{name}: {rounds} rounds, not {args.rounds}")
        if outcome[weak]:
            faults.append(f"{name}: {outcome[weak]} rounds ended in the weak outcome")
        if not outcome[overlap]:
            faults.append(f"{name}: the cores never overlapped")

    if faults:
        print("check_litmus.py: FAIL: " + "; ".join(faults))
        sys.exit(1)
    print("check_litmus.py: ok, " + "; ".join(summary)
          + f"; Wait: {one} and {many} cycles")


if __name__ == "__main__":
    main()
