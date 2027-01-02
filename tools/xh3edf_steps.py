#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Turn a script of CSR accesses for the EDF unit, one of Escapement's
test/host/xh3edf/*.txt (their README.md gives the format), into the steps
sim/unit/tb_edf_script.v reads with $readmemh: four words a step, its kind, two
operands and the script's line, then a step of kind 0.

  w REGISTER value     1, the CSR's address, the value
  r REGISTER value     2, the CSR's address, the value the read must give
  t n                  3, 0, n ticks
  i line overrun       4, overrun, the line raised, 0xffffffff for none

The addresses are read from hazard3/hdl/hazard3_csr_addr.vh. A line that is none of
these stops the conversion, as it stops the host's replay.

  tools/xh3edf_steps.py SCRIPT.txt STEPS.hex
"""
import os
import re
import sys

# The only registers a script may name. The host's model holds the (m,k)-firm slots' too.
NAMES = ["EDFCTRL", "EDFTIME", "EDFSEL", "EDFARR", "EDFPER", "EDFDL", "EDFABS", "EDFCFG",
         "EDFOVR", "EDFNEXT", "EDFDONE", "EDFREL", "EDFLEAD", "EDFSTART"]


def addresses():
    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "..", "hazard3", "hdl", "hazard3_csr_addr.vh")) as f:
        found = dict(re.findall(r"localparam\s+(EDF\w+)\s*=\s*12'h([0-9a-f]+)", f.read()))
    return {n: int(found[n], 16) for n in NAMES}


def number(text, line):
    """Decimal, or hexadecimal after 0x, in 32 bits."""
    if not re.fullmatch(r"0[xX][0-9a-fA-F]+|[0-9]+", text):
        sys.exit(f"line {line}: {text!r} is no number")
    value = int(text, 16 if text[:2].lower() == "0x" else 10)
    if value > 0xFFFFFFFF:
        sys.exit(f"line {line}: {text} does not hold in 32 bits")
    return value


def steps(path):
    csr = addresses()
    out = []
    with open(path) as f:
        for line, text in enumerate(f, 1):
            fields = text.split("#", 1)[0].split()
            if not fields:
                continue
            kind = fields[0]
            if kind in ("w", "r") and len(fields) == 3 and fields[1] in csr:
                out.append((1 if kind == "w" else 2, csr[fields[1]],
                            number(fields[2], line), line))
            elif kind == "t" and len(fields) == 2:
                out.append((3, 0, number(fields[1], line), line))
            elif kind == "i" and len(fields) == 3 and fields[2] in ("0", "1"):
                level = 0xFFFFFFFF if fields[1] == "-1" else number(fields[1], line)
                out.append((4, int(fields[2]), level, line))
            else:
                sys.exit(f"{path}:{line}: not a step: {text.strip()}")
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__.strip().splitlines()[-1].strip())
    with open(sys.argv[2], "w") as f:
        for step in steps(sys.argv[1]) + [(0, 0, 0, 0)]:
            f.write(" ".join(f"{w:08x}" for w in step) + "\n")


if __name__ == "__main__":
    main()
