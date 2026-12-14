#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check what sw/edf/SoakEDF.c left, as fpga/build-sim/soc_sim or tools/fpga_run.py
print it (SoakEDF.c gives the command).

    --seconds N      the run lasted at least N of its seconds, with no error, the
                     watchdog armed, and each periodic task ran at least 90 % of the
                     instances its period gives, the event-driven one of task 0's
    --reset timer    the watchdog reset the SoC, its time out (SoakEDFHang.elf)
    --reset force    it reset it through TRIGGER (SoakEDFForce.elf)

A reset must come at second 3, where the image traps, and SCRATCH0, read again after
the reset, must hold the seconds of the run: the watchdog kept it.
"""

import argparse
import re
import sys

MARKER = 0x50414B53
MARKER_RESET = 0x54535352
REASONS = {"timer": 1, "force": 2}
PARTS = ["task 0", "task 1", "task 2", "task 3", "task 4", "event-driven task", "idle loop",
         "heartbeat"]
TRAP_AT = 3
PERIODS = [100, 250, 400, 1000, 2000]   # SoakEDF.c's Tasks, in ticks


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--seconds", type=int, default=1)
    ap.add_argument("--reset", choices=sorted(REASONS))
    args = ap.parse_args()

    values, activity = {}, {}
    for line in sys.stdin:
        m = re.match(r"(Soak\w+): (\d+)$", line.strip())
        if m:
            values[m.group(1)] = int(m.group(2))
        m = re.match(r"dump SoakActivity (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            activity[int(m.group(1))] = int(m.group(2), 16)
    needed = ["SoakMarker", "SoakSeconds", "SoakReason", "SoakScratch", "SoakLate",
              "SoakOverruns", "SoakStalled", "SoakMemory", "SoakUnarmed", "SoakSecond"]
    missing = [n for n in needed if n not in values] + \
              [f"SoakActivity {i}" for i in range(len(PARTS)) if i not in activity]
    if missing:
        sys.exit("check_soak.py: not in the input: " + ", ".join(missing))

    faults = []
    seconds = values["SoakSeconds"]
    for name, what in [("SoakLate", "instances ended past their deadline"),
                       ("SoakOverruns", "overruns"),
                       ("SoakStalled", "parts that did not move in a second"),
                       ("SoakMemory", "words of the buffer changed"),
                       ("SoakUnarmed", "seconds with the watchdog disarmed")]:
        if values[name]:
            faults.append(f"{values[name]} {what}")
    if args.reset:
        if values["SoakMarker"] != MARKER_RESET:
            faults.append(f"no reset: the marker is 0x{values['SoakMarker']:08x}")
        if values["SoakReason"] != REASONS[args.reset]:
            faults.append(f"REASON is {values['SoakReason']}, not {REASONS[args.reset]}")
        if seconds != TRAP_AT:
            faults.append(f"the reset came after {seconds} seconds, not {TRAP_AT}")
        if values["SoakScratch"] != seconds:
            faults.append(f"SCRATCH0 holds {values['SoakScratch']}, not the {seconds} seconds")
    else:
        if values["SoakMarker"] != MARKER:
            faults.append(f"the marker is 0x{values['SoakMarker']:08x}: "
                          + ("the watchdog reset the SoC" if values["SoakMarker"] == MARKER_RESET
                             else "the image did not start"))
        if values["SoakReason"] != 0:
            faults.append(f"REASON is {values['SoakReason']} in a run never reset")
        if seconds < args.seconds:
            faults.append(f"{seconds} seconds, not {args.seconds}")
        ticks = (seconds - 1) * values["SoakSecond"]
        for i, period in enumerate(PERIODS):
            if activity[i] < 0.9 * ticks // period:
                faults.append(f"task {i} ran {activity[i]} times, not about {ticks // period}")
        if activity[5] < 0.9 * activity[0]:
            faults.append(f"the event-driven task ran {activity[5]} times for task 0's "
                          f"{activity[0]}")
        for i, part in enumerate(PARTS):
            if activity[i] == 0:
                faults.append(f"the {part} never ran")

    if faults:
        print("check_soak.py: FAIL: " + "; ".join(faults))
        sys.exit(1)
    if args.reset:
        print(f"check_soak.py: ok, reset by the watchdog ({args.reset}) after {seconds} "
              "seconds, SCRATCH0 kept")
    else:
        print(f"check_soak.py: ok, {seconds} seconds without error, "
              + ", ".join(f"{activity[i]}" for i in range(len(PARTS))) + " runs")


if __name__ == "__main__":
    main()
