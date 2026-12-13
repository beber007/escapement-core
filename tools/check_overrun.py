#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check a run of sw/edf/CheckOverrun.c, read from the bench's output on stdin (its
docstring gives the command): overruns as Escapement's hard kernel handles them.

Task 0 has a period of 100 ticks; its instance 1 runs 250 ticks. Its arrivals at +200
and +300 find it active: each is an overrun, counted, its hook called with the task's
argument, its release skipped, the instance keeping its arrival. Instance 2 arrives at
+400. With CheckStop, the hook stops the system at the first overrun: nothing runs
after it.
"""

import re
import sys

SLACK = 2   # ticks from an arrival to its start, or from an instant to the code seeing it


def main():
    sym, dump = {}, {}
    for line in sys.stdin:
        m = re.match(r"dump (\w+) (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            dump.setdefault(m.group(1), {})[int(m.group(2))] = int(m.group(3), 16)
            continue
        m = re.match(r"(\w+): (\d+)$", line.strip())
        if m:
            sym[m.group(1)] = int(m.group(2))
    need = ["Instances", "Ends", "HookCalls", "HookArgument", "HookTime", "Overruns",
            "TaskOverruns", "KeptArrival", "Progress", "OtherRuns", "CheckStop"]
    missing = [n for n in need if n not in sym] + [n for n in ("Starts", "Arrivals")
                                                     if len(dump.get(n, {})) < 8]
    if missing:
        sys.exit(f"check_overrun: missing from the run: {', '.join(missing)}")
    arrivals = [dump["Arrivals"][k] for k in range(8)]
    starts = [dump["Starts"][k] for k in range(8)]
    a0 = arrivals[0]
    errors = []

    def expect(what, ok):
        if not ok:
            errors.append(what)

    if sym["CheckStop"]:
        expect(f"2 instances started, not {sym['Instances']}", sym["Instances"] == 2)
        expect(f"1 instance ended, not {sym['Ends']}", sym["Ends"] == 1)
        expect(f"1 hook call, not {sym['HookCalls']}", sym["HookCalls"] == 1)
        expect(f"the hook at the arrival +200, not at +{sym['HookTime'] - a0}",
               0 <= sym["HookTime"] - (a0 + 200) <= SLACK)
        expect(f"the long instance stopped at +200, not at +{sym['Progress'] - a0}",
               -SLACK <= sym["Progress"] - (a0 + 200) <= SLACK)
        expect(f"task 1 run once, not {sym['OtherRuns']} times", sym["OtherRuns"] == 1)
        first = 2
    else:
        expect(f"2 hook calls, not {sym['HookCalls']}", sym["HookCalls"] == 2)
        expect(f"the last hook at +300, not at +{sym['HookTime'] - a0}",
               0 <= sym["HookTime"] - (a0 + 300) <= SLACK)
        expect(f"2 overruns, not {sym['Overruns']}", sym["Overruns"] == 2)
        expect(f"2 overruns of task 0, not {sym['TaskOverruns']}", sym["TaskOverruns"] == 2)
        expect(f"the long instance's arrival kept at +100, not +{sym['KeptArrival'] - a0}",
               sym["KeptArrival"] == a0 + 100)
        expect(f"every instance ended ({sym['Ends']} of {sym['Instances']})",
               sym["Ends"] in (sym["Instances"], sym["Instances"] - 1))
        expect(f"task 1 run, not {sym['OtherRuns']} times", sym["OtherRuns"] >= 1)
        first = 8
    expect(f"the hook given task 0's argument, not 0x{sym['HookArgument']:x}",
           sym["HookArgument"] == 0x5a)
    want = [0, 100, 400, 500, 600, 700, 800, 900]
    for k in range(first):
        expect(f"instance {k} arriving at +{want[k]}, not +{arrivals[k] - a0}",
               arrivals[k] - a0 == want[k])
        expect(f"instance {k} starting within {SLACK} ticks of its arrival, "
               f"not {starts[k] - arrivals[k]}", 0 <= starts[k] - arrivals[k] <= SLACK)
    for e in errors:
        print(f"error: {e}")
    if errors:
        sys.exit(1)
    mode = "stops at the first" if sym["CheckStop"] else "goes on after each"
    print(f"ok: overruns counted, their releases skipped, the hook called; the system {mode}")


if __name__ == "__main__":
    main()
