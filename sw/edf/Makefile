# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Images for Xh3edf, run by sim/rp2350/tb-edf: make ESCAPEMENT=<a checkout of Escapement>.
# LatencyEDF.elf is Escapement's LatencyPico2.c built against this kernel, unchanged.

ESCAPEMENT ?= $(HOME)/projects/escapement
PICO2      := $(ESCAPEMENT)/Escapement/CORTEX-Mx/RP2350/Examples/pico2
CC         := riscv64-elf-gcc
ARCH       := -march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32 -mstrict-align
CFLAGS     := $(ARCH) -O2 -g -ffreestanding -nostdlib -Wall -I.
KERNEL     := edf_a.S edf.c
DEPS       := $(KERNEL) edf.h Escapement.h edf.ld Makefile

all: build/LatencyEDF.elf build/CheckEDF.elf build/LatencyEDFW.elf build/CheckEDFW.elf \
     build/LatencyTick.elf build/LatencyTickW.elf build/LatencyTickWL.elf build/CheckEDFWL.elf \
     build/CheckTies.elf build/CheckTiesPreempt.elf

build/LatencyEDF.elf: $(PICO2)/LatencyPico2.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

build/CheckEDF.elf: CheckEDF.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# The same for a core with windows of registers too, run by sim/rp2350/tb-edfw.
build/LatencyEDFW.elf: $(PICO2)/LatencyPico2.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

build/CheckEDFW.elf: CheckEDF.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

# Timed from the tick of the arrival: without windows, with, and with windows and the
# release one tick early (EDF_LEAD).
build/LatencyTick.elf: LatencyTick.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

build/LatencyTickW.elf: LatencyTick.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

build/LatencyTickWL.elf: LatencyTick.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

build/CheckEDFWL.elf: CheckEDF.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

# Two tasks whose deadlines fall equal while one runs (CheckEDF.c, CHECK_TIES): the
# arrival does not preempt, or with EDF_TIES_PREEMPT does, as in Escapement 0.2.
build/CheckTies.elf: CheckEDF.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DCHECK_TIES -T edf.ld $(KERNEL) $< -o $@

build/CheckTiesPreempt.elf: CheckEDF.c $(DEPS)
	mkdir -p build
	$(CC) $(CFLAGS) -DCHECK_TIES -DEDF_TIES_PREEMPT -T edf.ld $(KERNEL) $< -o $@

clean:
	rm -rf build

.PHONY: all clean
