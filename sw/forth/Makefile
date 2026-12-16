# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Escapement Forth on the board's SoC (platform_core.c): make FORTH=<a checkout of
# escapement-forth>, then run it in the simulated SoC, or load it on the board. Its words
# run in U-mode behind the PMP (docs/umode.md); make machine builds build-m/forth.elf,
# all of it in M-mode, as before:
#
#   fpga/build-sim/soc_sim sw/forth/build/forth.elf --console --cycles 4000000000
#   (on the board, OpenOCD loads it and leaves it running: fpga/BOARD-CHECKS.md, step 6)
#
# Its dictionary is cut to fit the SoC's 64 KiB, which needs an escapement-forth whose
# src/forth.h lets a platform set FORTH_WORDS, FORTH_CODE and FORTH_NAMES.

FORTH   ?= $(HOME)/projects/escapement-forth
include ../deps.mk
include ../../fpga/clock.mk
EDF     := ../edf
CC      := riscv64-elf-gcc
ARCH    := -march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32 -mstrict-align
SIZES   := -DFORTH_WORDS=384 -DFORTH_CODE=4096 -DFORTH_NAMES=3072
CFLAGS  := $(ARCH) -O2 -g -std=c99 -ffreestanding -nostdlib -Wall -fwrapv \
           -DEDF_WINDOWS -DEDF_TICK_CYCLES=$(EDF_TICK_CYCLES) -DSOC_KHZ=$(SOC_KHZ) $(SIZES) \
           -I$(EDF) -I$(FORTH)/src
LDFLAGS := -T $(EDF)/edf.ld -Wl,--defsym=__sram_size=0x10000 -lgcc
MBUILD  ?= build-m

SOURCES := platform_core.c $(FORTH)/src/forth.c $(FORTH)/src/slots.c \
           $(EDF)/edf.c $(EDF)/edf_a.S
HEADERS := $(FORTH)/src/forth.h $(FORTH)/src/forth_platform.h $(FORTH)/src/slots.h \
           $(EDF)/edf.h $(EDF)/Escapement.h $(EDF)/uart.h

all: umode

machine: $(MBUILD)/forth.elf

$(MBUILD)/forth.elf: $(SOURCES) $(HEADERS) Makefile $(EDF)/edf.ld
	mkdir -p $(MBUILD)
	$(CC) $(CFLAGS) $(SOURCES) $(LDFLAGS) -o $@
	riscv64-elf-size $@

# In U-mode (docs/umode.md, step 4), the default: each source an object of its own, for
# forth_u.ld to put the Forth's data in the high half.
UBUILD  ?= build
# The code space 2 KiB less, 14 KiB, for the Forth's data and a 4 KiB U-mode stack to fit
# in the high half.
UCFLAGS := $(subst -DFORTH_CODE=4096,-DFORTH_CODE=3584,$(CFLAGS)) -DEDF_UMODE $(UEXTRA)
UOBJS   := $(UBUILD)/platform_core.o $(UBUILD)/forth.o $(UBUILD)/slots.o \
           $(UBUILD)/edf.o $(UBUILD)/edf_a.o

umode: $(UBUILD)/forth.elf

$(UBUILD)/%.o: %.c $(HEADERS) Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@
$(UBUILD)/%.o: $(FORTH)/src/%.c $(HEADERS) Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@
$(UBUILD)/%.o: $(EDF)/%.c $(HEADERS) Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@
$(UBUILD)/%.o: $(EDF)/%.S $(HEADERS) Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@

$(UBUILD)/forth.elf: $(UOBJS) forth_u.ld
	$(CC) $(UCFLAGS) $(UOBJS) -T forth_u.ld -lgcc -o $@
	riscv64-elf-size -A $@ | grep -E "^\.(text|data|bss|ustack|udata|ubss) "

clean:
	rm -rf $(MBUILD) $(UBUILD)

.PHONY: all clean umode machine
