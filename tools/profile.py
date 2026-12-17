#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Sum up a window that sim/rp2350/tb printed with --profile, by function.

    sim/rp2350/tb IMAGE.elf --profile SYMBOL N | tools/profile.py IMAGE.elf

Each line "profile CYCLE PC" is a cycle and the PC in decode then, a stalled instruction
holding its cycles. Prints the functions in the order the core ran through them, with
the cycles of each stretch, then the cycles of each function over the window.
"""

import bisect
import os
import subprocess
import sys


def functions(elf):
    """The text symbols of ELF, as sorted starts and their names, from riscv64-elf-nm."""
    out = subprocess.run([os.environ.get("NM", "riscv64-elf-nm"), "-n", elf], capture_output=True, text=True,
                         check=True).stdout
    starts, names = [], []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[1] in "tT":
            starts.append(int(parts[0], 16))
            names.append(parts[2])
    return starts, names


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    starts, names = functions(sys.argv[1])
    stretches, totals, cycles = [], {}, 0
    for line in sys.stdin:
        parts = line.split()
        if len(parts) != 3 or parts[0] != "profile":
            continue
        pc = int(parts[2], 16)
        i = bisect.bisect_right(starts, pc) - 1
        name = names[i] if i >= 0 else "?"
        if stretches and stretches[-1][0] == name:
            stretches[-1][1] += 1
        else:
            stretches.append([name, 1])
        totals[name] = totals.get(name, 0) + 1
        cycles += 1
    if not cycles:
        sys.exit("profile.py: no profile line on the input")
    print(f"{cycles} cycles, in the order run:")
    for name, n in stretches:
        print(f"  {n:5d}  {name}")
    print("by function:")
    for name, n in sorted(totals.items(), key=lambda t: -t[1]):
        print(f"  {n:5d}  {100 * n / cycles:5.1f} %  {name}")


if __name__ == "__main__":
    main()
