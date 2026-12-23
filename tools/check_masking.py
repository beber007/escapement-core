#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check soc_sim --masking on an image whose masked sections are known.

    fpga/build-sim/soc_sim sw/edf/build-fpga/MaskCheck.elf --masking --dump Results 7 \\
        | tools/check_masking.py

MaskCheck.S masks three times: with an interrupt pending all along, with one from the
middle on, and with none. Then it holds one back by its bit of mie alone, takes two
sources off, one's section within reach of the other's, and takes one interrupt three
times at the same place. It times its loops with mcycle; soc_sim must have found each
section once, as long as its loops, and the interrupt held back as long as the loop
that followed its request, within SLACK cycles, those of the instructions around it. It
must have found nothing else, and its totals must be the sums of its rows, but for the
cycles with a source off: two are off at once there, and the image times them.
"""

import re
import sys

SLACK = 20
MARKER = 0x4d41534b


def main():
    results, sites, totals = {}, {}, {}
    for line in sys.stdin:
        m = re.match(r"dump Results (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            results[int(m.group(1))] = int(m.group(2), 16)
        m = re.match(r"masking core (\d): (\d+) cycles (masked|with a source off)\D*(\d+)",
                     line)
        if m:
            totals[m.group(1), m.group(3)] = int(m.group(2)), int(m.group(4))
        m = re.match(r"masking (\d) (\S+)((?: \d+){6})$", line.strip())
        if m:
            name = re.sub(r"0x[0-9a-f]+:|\+\d+$", "", m.group(2))
            sites.setdefault((m.group(1), name), []).append(
                [int(n) for n in m.group(3).split()])
    if len(results) < 7 or results[0] != MARKER:
        sys.exit("check_masking.py: MaskCheck did not run to its end")
    first, second, taken, source, both, places = (results[i] for i in range(1, 7))
    errors = []

    def near(what, got, want):
        if not want <= got <= want + SLACK:
            errors.append(f"{what}: {got} cycles, not {want} to {want + SLACK}")

    for core in "01":
        rows = [r for (c, name), found in sites.items() for r in found
                if c == core and not name.startswith("mie")]
        got, want = totals.get((core, "masked")), tuple(sum(r[i] for r in rows) for i in (1, 3))
        if got != want:
            errors.append(f"core {core}, masked and held back: {got} in all, but {want} "
                          "over the sections")
    off, pending = totals.get(("0", "with a source off"), (0, 0))
    near("the sources off", off, source + both - SLACK // 2)
    held = sum(r[3] for (c, name), found in sites.items() for r in found
               if name.startswith("mie"))
    if pending != held or ("1", "with a source off") in totals:
        errors.append(f"a source off, held back: {pending} cycles in all, but {held} over "
                      "the sections, all of core 0")

    # The site, the cycles masked, those of them with an interrupt held back. The two
    # sources off are each so for two loops of the three, whose own cycles differ a little.
    for name, masked, held in [("HeldFirst", first, first),
                               ("HeldSecond", 2 * second, second),
                               ("HeldNone", second, 0),
                               ("mie3:HeldSource", source, source),
                               ("mie3:SourceOuter", both * 2 // 3 - SLACK // 2, 0),
                               ("mie11:SourceInner", both * 2 // 3 - SLACK // 2, 0)]:
        rows = sites.pop(("0", name), [])
        if len(rows) != 1 or rows[0][0] != 1:
            errors.append(f"{name}: found as {rows}, not one section")
            continue
        _, m, longest, h, waits, longest_wait = rows[0]
        near(f"{name}, masked", m, masked)
        if held:
            near(f"{name}, held back", h, held)
        elif h:
            errors.append(f"{name}: an interrupt held back {h} cycles, none was raised")
        if longest != m or longest_wait != h or waits != (1 if held else 0):
            errors.append(f"{name}: longest {longest} of {m}, {waits} waits, the longest "
                          f"{longest_wait} of {h}")
    traps = sites.pop(("0", "trap:irq3"), [[0] * 6])[0]
    if taken != 6 or traps[0] != taken:
        errors.append(f"{taken} interrupts taken, sections {traps[0]}; not 6")
    if not taken <= traps[3] <= traps[1] <= taken * SLACK:
        errors.append(f"trap:irq3: {traps[1]} cycles masked, {traps[3]} held back")
    if places != 1:
        errors.append(f"the last three interrupts taken at {places} places, not one")
    # The code before main, core 0's and core 1's, which stays there.
    sites.pop(("0", "0x00000000"), None)
    if sites.pop(("1", "0x00000000"), None) is None:
        errors.append("core 1's masked sections are not there")
    if sites:
        errors.append(f"sections no code of MaskCheck has: {sites}")
    for e in errors:
        print("error:", e)
    if errors:
        sys.exit(1)
    print(f"ok: the masked sections found, an interrupt held back {first} and {second} "
          "cycles and as many counted, a few more around them")


if __name__ == "__main__":
    main()
