# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Escapement Forth on the board's SoC (platform_core.c): make FORTH=<a checkout of
# escapement-forth>, then run it in the simulated SoC, or load it on the board:
#
#   fpga/build-sim/soc_sim sw/forth/build/forth.elf --console --cycles 4000000000
#   (on the board, OpenOCD loads it and leaves it running: fpga/BOARD-CHECKS.md, step 6)
#
# Its dictionary is cut to fit the SoC's 64 KiB, which needs an escapement-forth whose
# src/forth.h lets a platform set FORTH_WORDS, FORTH_CODE and FORTH_NAMES.

FORTH   ?= $(HOME)/projects/escapement-forth
EDF     := ../edf
CC      := riscv64-elf-gcc
ARCH    := -march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32 -mstrict-align
SIZES   := -DFORTH_WORDS=384 -DFORTH_CODE=4096 -DFORTH_NAMES=3072
CFLAGS  := $(ARCH) -O2 -g -std=c99 -ffreestanding -nostdlib -Wall -fwrapv \
           -DEDF_WINDOWS -DEDF_TICK_CYCLES=125 $(SIZES) -I$(EDF) -I$(FORTH)/src
LDFLAGS := -T $(EDF)/edf.ld -Wl,--defsym=__sram_size=0x10000 -lgcc
BUILD   ?= build

SOURCES := platform_core.c $(FORTH)/src/forth.c $(FORTH)/src/slots.c \
           $(EDF)/edf.c $(EDF)/edf_a.S
HEADERS := $(FORTH)/src/forth.h $(FORTH)/src/forth_platform.h $(FORTH)/src/slots.h \
           $(EDF)/edf.h $(EDF)/Escapement.h $(EDF)/uart.h

all: $(BUILD)/forth.elf

$(BUILD)/forth.elf: $(SOURCES) $(HEADERS) Makefile $(EDF)/edf.ld
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) $(SOURCES) $(LDFLAGS) -o $@
	riscv64-elf-size $@

clean:
	rm -rf $(BUILD)

.PHONY: all clean
