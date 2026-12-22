#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Compare the unit Escapement's target is written for with this core's.

    tools/check_target.py ESCAPEMENT

ESCAPEMENT is a checkout of Escapement. Its Escapement/RISC-V/Escapement_Xh3edf.h copies
the numbers of the unit's CSRs, its slots and the first of its lines: each must be that
of hazard3/hdl/hazard3_csr_addr.vh and of sim/rp2350/config_rp2350.vh, which the benches
and the SoC take. Prints what differs, and fails on it, on a CSR this core does not
have, and on one the target uses that its header no longer defines as a plain number.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CSRS = ROOT / "hazard3/hdl/hazard3_csr_addr.vh"
CONFIG = ROOT / "sim/rp2350/config_rp2350.vh"
# Those the target needs, so that a definition gone or renamed shows.
NEEDED = {"EDFCTRL", "EDFTIME", "EDFSEL", "EDFARR", "EDFPER", "EDFDL", "EDFABS",
          "EDFCFG", "EDFOVR", "EDFNEXT", "EDFDONE", "EDFREL"}


def number(name: str, value: str) -> int:
    value = value.split("/*")[0].split("//")[0].strip()
    try:
        return int(value, 0)
    except ValueError:
        sys.exit(f"check_target.py: XH3EDF_{name} is {value!r}, not a number")


def main() -> int:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    header = Path(sys.argv[1]) / "Escapement/RISC-V/Escapement_Xh3edf.h"
    if not header.is_file():
        sys.exit(f"check_target.py: no {header}: Escapement is older than its target")
    text = header.read_text(encoding="utf-8")
    target = {name: number(name, value) for name, value in
              re.findall(r"^\s*#\s*define\s+XH3EDF_(EDF\w+)\s+(.*)$", text, re.M)}
    missing = sorted(NEEDED - target.keys())
    if missing:
        sys.exit(f"check_target.py: {header} defines no {', '.join(missing)}")
    core = dict(re.findall(r"^localparam (EDF\w+)\s*=\s*12'h([0-9a-f]+);",
                           CSRS.read_text(encoding="utf-8"), re.M))
    pairs = [(name, value, int(core[name], 16) if name in core else None)
             for name, value in target.items()]
    config = CONFIG.read_text(encoding="utf-8")
    for name, parameter in (("SLOTS", "EDF_SLOTS"), ("IRQ_BASE", "EDF_IRQ_BASE")):
        ours = re.search(rf"^\s*#\s*define\s+XH3EDF_{name}\s+(.*)$", text, re.M)
        theirs = re.search(rf"\b{parameter}\s*=\s*(\d+)", config)
        if not ours or not theirs:
            sys.exit(f"check_target.py: no {name} in {header if not ours else CONFIG}")
        pairs.append((name, number(name, ours[1]), int(theirs[1])))
    wrong = [pair for pair in pairs if pair[1] != pair[2]]
    for name, ours, theirs in wrong:
        print(f"{name}: {ours:#x} in Escapement, "
              f"{'absent' if theirs is None else hex(theirs)} here")
    if not wrong:
        print(f"Escapement's target: {len(target)} CSRs, "
              "the slots and the lines as here")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
