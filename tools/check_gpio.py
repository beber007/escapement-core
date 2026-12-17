#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check the GPIO an image of Escapement's port drove on the SoC (soc_sim --gpio-log).

  check_gpio.py LOG [--blink PIN:HIGH:LOW]... [--pulses PIN]... [--skip US]
                [--tolerance FRACTION] [--cycles-per-us N] [--chip-mhz MHZ]

--blink: PIN must go high for HIGH and low for LOW microseconds, each time within the
tolerance, 2 % by default, as the Pico 2's Renode suite asks with "Assert LED Is
Blinking". --pulses: PIN must rise and fall at least once. The microseconds are the
SoC's timer's, SOC_KHZ / 1000 cycles each on average by default (fpga/clock.mk,
fpga/soc_ticks.v); for --blink, the first SKIP of them, 5 ms by default, are left out,
as the suite runs 5 to 20 ms before it looks. Exit 1 on any failure.

The kernel's own delays are cycles, which the SoC runs 18.75 to the microsecond, at its
18.75 MHz, where a Pico 2 runs 150: 700 cycles from an alarm to a pin are 4.7 us there
and 37 us here, past 2 % of a millisecond. --chip-mhz 150 counts each span's distance
from its want in the chip's time instead, the cycles it took over the chip's frequency:
the time base, the timer's microsecond, is the same on both.
"""
import argparse
import sys

from soc_clock import soc_khz


def edges(changes, pin):
    """The (cycle, level) of each change of pin, from the log's (cycle, value)."""
    out, level = [], 0
    for cycle, value in changes:
        bit = value >> pin & 1
        if bit != level:
            out.append((cycle, bit))
            level = bit
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("log")
    p.add_argument("--blink", action="append", default=[])
    p.add_argument("--pulses", action="append", type=int, default=[])
    p.add_argument("--skip", type=float, default=5000)
    p.add_argument("--tolerance", type=float, default=0.02)
    p.add_argument("--cycles-per-us", type=float, default=soc_khz() / 1000)
    p.add_argument("--chip-mhz", type=float)
    args = p.parse_args()

    changes = []
    with open(args.log) as f:
        for line in f:
            cycle, value = line.split()
            changes.append((int(cycle), int(value, 16)))
    start = args.skip * args.cycles_per_us
    # The distance from a want, in microseconds of the SoC or of the chip.
    scale = args.cycles_per_us / args.chip_mhz if args.chip_mhz else 1
    ok = True

    for spec in args.blink:
        pin, high, low = spec.split(":")
        pin, want = int(pin), {1: float(high), 0: float(low)}
        e = [x for x in edges(changes, pin) if x[0] >= start]
        spans = {1: [], 0: []}
        for (c0, level), (c1, _) in zip(e, e[1:]):
            spans[level].append((c1 - c0) / args.cycles_per_us)
        good = all(spans[k] for k in (0, 1)) and all(
            abs(t - want[k]) * scale <= args.tolerance * want[k]
            for k in (0, 1) for t in spans[k])
        ok &= good
        text = ", ".join(
            f"{'high' if k else 'low'} {len(spans[k])} times, "
            + (f"{min(spans[k]):.1f} to {max(spans[k]):.1f} us" if spans[k]
               else "never")
            + f" (want {want[k]:g})" for k in (1, 0))
        print(f"{'ok  ' if good else 'FAIL'} GPIO {pin}: {text}")

    for pin in args.pulses:
        rises = sum(1 for _, level in edges(changes, pin) if level)
        falls = sum(1 for _, level in edges(changes, pin) if not level)
        good = rises > 0 and falls > 0
        ok &= good
        print(f"{'ok  ' if good else 'FAIL'} GPIO {pin}: {rises} rises, {falls} falls")

    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
