# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""The SoC's clock in kHz, for the tools that turn cycles into time: SOC_KHZ from the
environment, else fpga/clock.mk's default, as make builds the SoC and its images."""

import os
import re

CLOCK_MK = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        "fpga", "clock.mk")


def soc_khz():
    if os.environ.get("SOC_KHZ"):
        return int(os.environ["SOC_KHZ"])
    with open(CLOCK_MK, encoding="utf-8") as f:
        m = re.search(r"^SOC_KHZ\s*\?=\s*(\d+)", f.read(), re.M)
    if not m:
        raise SystemExit(f"{CLOCK_MK}: no SOC_KHZ")
    return int(m.group(1))
