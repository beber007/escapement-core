# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The SoC's clock, the one place it is set: fpga/Makefile, sw/edf/Makefile and
# sw/forth/Makefile include this. SOC_KHZ the clock, which the board's PLL makes from its
# 25 MHz (ecppll must reach it exactly); TICK_US the kernel's tick, a whole number of
# microseconds and of cycles. Each can be set on make's command line.
#
# The hardware takes SOC_KHZ as a define: TIMER0's and the watchdog's microsecond, the
# UART's divisor at reset, the I2C's weight of a cycle (fpga/soc.v). The software takes
# SOC_KHZ and EDF_TICK_CYCLES; soc_sim.cpp SOC_KHZ.

SOC_KHZ ?= 12500
TICK_US ?= 10

SOC_MHZ         := $(shell echo "$(SOC_KHZ)" | awk '{ printf "%g", $$1 / 1000 }')
EDF_TICK_CYCLES := $(shell echo "$(SOC_KHZ) $(TICK_US)" | awk '{ printf "%d", $$1 * $$2 / 1000 }')

ifneq ($(shell echo "$(SOC_KHZ) $(TICK_US)" | awk '{ print ($$1 * $$2) % 1000 }'),0)
$(error fpga/clock.mk: a tick of $(TICK_US) us is not a whole number of cycles at $(SOC_KHZ) kHz)
endif
ifneq ($(shell echo "$(SOC_KHZ)" | awk '{ print 150000 % $$1 }'),0)
$(error fpga/clock.mk: $(SOC_KHZ) kHz does not divide 150 MHz, the I2C's counts' clock)
endif
