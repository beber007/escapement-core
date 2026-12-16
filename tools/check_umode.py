#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check the output of a U-mode test (docs/umode.md) read on stdin: its Results, dumped
by the bench, must start with the test's marker, then no error.

  UmodeCheck.S  0x554D4F44, then the failed checks
  CheckUser.c   0x55534552, then the errors
  UpmpCheck.S   0x55504D50, the traps counted, then the first that differs plus one
"""
import re
import sys

ERRORS = {0x554D4F44: ("UmodeCheck", 1), 0x55534552: ("CheckUser", 1), 0x55504D50: ("UpmpCheck", 2)}

words = {int(i): int(v, 16) for i, v in re.findall(r"^dump Results (\d+) (0x[0-9a-f]+)", sys.stdin.read(), re.M)}
marker = words.get(0)
if marker not in ERRORS:
    print(f"check_umode.py: error: no marker, Results[0] {marker if marker is None else hex(marker)}")
    sys.exit(1)
name, index = ERRORS[marker]
if words.get(index, 1) != 0:
    print(f"check_umode.py: error: {name}: Results[{index}] {words.get(index)!r:}, not 0")
    sys.exit(1)
print(f"check_umode.py: ok, {name}: " + " ".join(f"{words[k]:#x}" for k in sorted(words)))
