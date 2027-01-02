#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check a run of sw/edf/CheckMargin.c, read from the bench's output on stdin (its header
gives the command): no optional instance admitted ends at its deadline or after, whatever
execution it declares, the shortest being admitted and the longest dropped.
"""

import re
import sys

FIRST, SWEEP = 80, 120   # the executions declared, 80 to 199 ticks for a deadline of 200
LEAST = 25               # admitted of them, at the least: 30 measured (2027-01-02, tb-edfmk)


def main():
    sym = {}
    for line in sys.stdin:
        if m := re.match(r"(\w+): (\d+)$", line.strip()):
            sym[m.group(1)] = int(m.group(2))
    if missing := [n for n in ("Optional", "Admitted", "Late", "Longest") if n not in sym]:
        sys.exit(f"check_margin: missing from the run: {', '.join(missing)}")
    errors = []
    if sym["Optional"] != SWEEP:
        errors.append(f"{sym['Optional']} optional instances, not {SWEEP}: run longer")
    if not LEAST <= sym["Admitted"] < SWEEP:
        errors.append(f"{sym['Admitted']} admitted of {SWEEP}: too few, or all")
    if sym["Longest"] != FIRST + sym["Admitted"] - 1:
        errors.append("those admitted are not the shortest")
    if sym["Late"]:
        errors.append(f"{sym['Late']} admitted ended at their deadline or after")
    for e in errors:
        print("error:", e)
    print(f"{sym['Admitted']} admitted, the longest of {sym['Longest']} ticks:",
          "FAIL" if errors else "ok")
    sys.exit(bool(errors))


if __name__ == "__main__":
    main()
