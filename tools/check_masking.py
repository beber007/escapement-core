#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check soc_sim --masking on an image whose masked sections are known.

    fpga/build-sim/soc_sim sw/edf/build-fpga/MaskCheck.elf --masking --dump Results 4 \\
        | tools/check_masking.py

MaskCheck.S masks three times: with an interrupt pending all along, with one from the
middle on, and with none. It times its loops with mcycle; soc_sim must have found each
section once, as long as its loops, and the interrupt held back as long as the loop
that followed its request, within SLACK cycles, those of the instructions around it.
"""

import re
import sys

SLACK = 20
MARKER = 0x4d41534b


def main():
    results, sites = {}, {}
    for line in sys.stdin:
        m = re.match(r"dump Results (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            results[int(m.group(1))] = int(m.group(2), 16)
        m = re.match(r"masking 0 (\S+)((?: \d+){6})$", line.strip())
        if m:
            name = re.sub(r"^0x[0-9a-f]+:|\+\d+$", "", m.group(1))
            sites.setdefault(name, []).append([int(n) for n in m.group(2).split()])
    if len(results) < 4 or results[0] != MARKER:
        sys.exit("check_masking.py: MaskCheck did not run to its end")
    first, second, taken = results[1], results[2], results[3]
    errors = []

    def near(what, got, want):
        if not want <= got <= want + SLACK:
            errors.append(f"{what}: {got} cycles, not {want} to {want + SLACK}")

    # The site, the cycles masked, those of them with an interrupt held back.
    for name, masked, held in [("HeldFirst", first, first),
                               ("HeldSecond", 2 * second, second),
                               ("HeldNone", second, 0)]:
        rows = sites.get(name, [])
        if len(rows) != 1 or rows[0][0] != 1:
            errors.append(f"{name}: found as {rows}, not one section")
            continue
        _, m, longest, h, waits, longest_wait = rows[0]
        near(f"{name}, masked", m, masked)
        if held:
            near(f"{name}, held back", h, held)
        elif h:
            errors.append(f"{name}: {h} cycles held back, none pending")
        if longest != m or longest_wait != h or waits != (1 if held else 0):
            errors.append(f"{name}: longest {longest} of {m}, {waits} waits, the longest "
                          f"{longest_wait} of {h}")
    if taken != 2 or sum(r[0] for r in sites.get("trap:irq3", [])) != 2:
        errors.append(f"{taken} interrupts taken, sections {sites.get('trap:irq3')}; not 2")
    for e in errors:
        print("error:", e)
    if errors:
        sys.exit(1)
    print(f"ok: the masked sections found, an interrupt held back {first} and {second} "
          "cycles and as many counted, a few more around them")


if __name__ == "__main__":
    main()
