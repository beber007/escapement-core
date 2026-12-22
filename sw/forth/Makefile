# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Escapement Forth on the board's SoC (platform_core.c), over Escapement's kernel on
# Xh3edf: make ESCAPEMENT=<a checkout of Escapement> FORTH=<one of escapement-forth>,
# then run it in the simulated SoC, or load it on the board. Its words run in U-mode
# behind the PMP (docs/umode.md); make machine builds build-m/forth.elf, all of it in M-mode:
#
#   fpga/build-sim/soc_sim sw/forth/build/forth.elf --console --cycles 4000000000
#   (on the board, OpenOCD loads it and leaves it running: fpga/BOARD-CHECKS.md, step 6)
#
# The M-mode build's dictionary is cut to fit the SoC's 64 KiB, which needs an
# escapement-forth whose src/forth.h lets a platform set FORTH_WORDS, FORTH_CODE and
# FORTH_NAMES.

ESCAPEMENT ?= $(HOME)/projects/escapement
FORTH      ?= $(HOME)/projects/escapement-forth
include ../deps.mk
include ../../fpga/clock.mk
ifneq ($(EDF_TICK_CYCLES),150)
$(error sw/forth: a tick of $(EDF_TICK_CYCLES) cycles, not Escapement's 150)
endif
RV      ?= riscv64-elf-
CC      := $(RV)gcc
E       := $(ESCAPEMENT)/Escapement
PICO2   := $(E)/CORTEX-Mx/RP2350/Examples/pico2
MBUILD  ?= build-m
UBUILD  ?= build
# The M-mode stack holds the console and a task of each depth: with the events, one more
# of 512 bytes, some 3.2 KiB in all, read in the code (2026-12-24). The code space gives
# them 2 KiB, and the link stops under MSTACK.
MCODE   := $(if $(findstring FORTH_EVENTS,$(MEXTRA)),3584,4096)
MSTACK  := 0x1000
MSIZES  := -DFORTH_WORDS=384 -DFORTH_CODE=$(MCODE) -DFORTH_NAMES=3072 $(MEXTRA)
CFLAGS  := -march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32 -mstrict-align \
           -O2 -g -std=gnu99 -ffreestanding -nostdlib -Wall -fwrapv -MMD -MP \
           -DESCAPEMENT_VERSION_HARD_XH3EDF -DESCAPEMENT_WINDOWS -DSOC_KHZ=$(SOC_KHZ) \
           -I$(PICO2) -I$(E)/CORTEX-Mx/RP2350 -I$(E)/RISC-V -I$(E)/CORTEX-Mx -I$(E) \
           -I$(FORTH)/src
OURS    := platform_core.o forth.o slots.o

# The kernel and its port, the objects each image of Escapement's Makefile links under
# KERNEL=XH3EDF, built by that Makefile with its own flags; each time (-B), as sw/edf's
# port, since it goes by dates and would keep those of another checkout.
KERNEL  := Escapement_RamEntry_rv.o Escapement_RISCV.o Escapement_Port.o \
           Escapement_Xh3edf_a.o Escapement_Xh3edf.o Escapement_Atomic_rv.o \
           Escapement_Interrupts.o Escapement_Xh3edf_Timer.o Escapement_Processor.o \
           EscapementHardXh3edf.o
kernel   = $(MAKE) -B -C $(PICO2) ARCH=riscv RISCV_CROSS_COMPILE=$(RV) KERNEL=XH3EDF \
           WINDOWS=1 $(2) B=$(abspath $(1))/kernel \
           $(addprefix $(abspath $(1))/kernel/,$(KERNEL))
LINK     = $(CC) $(CFLAGS) -Wl,--gc-sections $(addprefix $(1)/,$(OURS)) \
           $(addprefix $(1)/kernel/,$(KERNEL))

all: umode

# SDRAM says what of the Forth lies in the SDRAM (forth_u.ld), behind soc_sdram's cache:
# all, the default, the code space, the dictionary and the contexts, at the Forth's own
# sizes, the Pico's (64 KiB of code, 1024 words), 7 % slower than in the SRAM; words, the
# dictionary's entries, the names, the PAD and the control stack, as fast as the SRAM,
# 1024 words, 14 KiB of code; far, only the names, the PAD and the control stack, 384
# words (a loop of 100,000 DO LOOP turns on the board, 2026-12-17: 0.659 s all in the
# SRAM, 0.664 s far or words, 0.707 s all; without the cache 0.732 s words, 1.487 s all).
# What stays in the SRAM shares the U-mode region, UDATA bytes at the SRAM's top, with a
# 4 KiB U-mode stack: 8 KiB with all, 5.2 used on 2026-12-17, the kernel keeping 56;
# 32 KiB with far or words, whose 14 KiB of code stay there.
SDRAM   ?= all
INSDRAM := __attribute__((section(".sdram")))
USIZES_far   := -DFORTH_WORDS=384 -DFORTH_CODE=3584 '-DFORTH_KEEP_FAR=$(INSDRAM)'
USIZES_words := -DFORTH_CODE=3584 '-DFORTH_KEEP_FAR=$(INSDRAM)' '-DFORTH_KEEP_WORDS=$(INSDRAM)'
USIZES_all   := '-DFORTH_KEEP=$(INSDRAM)'
UDATA_far    := 0x8000
UDATA_words  := 0x8000
UDATA_all    := 0x2000
ifeq ($(USIZES_$(SDRAM)),)
$(error sw/forth: SDRAM=$(SDRAM), not far, words or all)
endif
UCFLAGS := $(CFLAGS) -DESCAPEMENT_BUDGET -DESCAPEMENT_UMODE $(USIZES_$(SDRAM)) \
           -DUDATA=$(UDATA_$(SDRAM)) $(UEXTRA)
SIZE     = $(RV)size -A $@ | grep -E "^\.(text|data|bss|stack_guard|ustack|udata|ubss) "

umode: $(UBUILD)/forth.elf

# The flags and the checkouts of the last build, in each folder's flags file: under
# others, the Forth's objects go, removed, not dated, since make 3.81, macOS's, dates to
# the second. Not under make -n, which builds nothing.
DRY_RUN := $(findstring n,$(filter-out --%,$(firstword -$(MAKEFLAGS))))
define flags
$(shell mkdir -p $(1); printf '%s\n' '$(subst ','\'',$(2) $(abspath $(ESCAPEMENT) $(FORTH)))' \
        > $(1)/flags.new; cmp -s $(1)/flags.new $(1)/flags && rm $(1)/flags.new || \
        { rm -f $(1)/*.o; mv $(1)/flags.new $(1)/flags; })
endef
ifeq ($(filter clean,$(MAKECMDGOALS))$(DRY_RUN),)
$(call flags,$(UBUILD),$(CC) $(UCFLAGS))
$(call flags,$(MBUILD),$(CC) $(CFLAGS) $(MSIZES))
endif

$(UBUILD)/%.o: %.c Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@
$(UBUILD)/%.o: $(FORTH)/src/%.c Makefile
	mkdir -p $(UBUILD)
	$(CC) $(UCFLAGS) -c $< -o $@

$(UBUILD)/forth.elf: $(addprefix $(UBUILD)/,$(OURS)) forth_u.ld FORCE
	$(call kernel,$(UBUILD),BUDGET=1 UMODE=1)
	$(call LINK,$(UBUILD)) -Wl,--defsym=UDATA=$(UDATA_$(SDRAM)) -T forth_u.ld -lgcc -o $@
	$(SIZE)

# MEXTRA=-DFORTH_EVENTS adds the words run on an event, EVENT, SIGNAL and AFTER, to the
# M-mode build, with an escapement-forth that has them: the kernel's event-driven tasks
# run in M-mode alone. Give it an MBUILD of its own.
#
# All of it in M-mode, in the SRAM: no PMP and no budget of the kernel's, to tell a fault
# of U-mode from another. Escapement's linker script, cut to the SoC's SRAM.
machine: $(MBUILD)/forth.elf

$(MBUILD)/%.o: %.c Makefile
	mkdir -p $(MBUILD)
	$(CC) $(CFLAGS) $(MSIZES) -c $< -o $@
$(MBUILD)/%.o: $(FORTH)/src/%.c Makefile
	mkdir -p $(MBUILD)
	$(CC) $(CFLAGS) $(MSIZES) -c $< -o $@

$(MBUILD)/soc.ld: $(E)/RISC-V/RP2350/RP2350_SRAM.ld Makefile
	mkdir -p $(MBUILD)
	sed 's/LENGTH = 520K/LENGTH = 64K/' $< > $@
	grep -q 'LENGTH = 64K' $@ || \
		{ rm -f $@; echo "$<: no LENGTH = 520K to cut" >&2; exit 1; }
	echo 'ASSERT(_OSEndRAM - _OSStackGuardEnd >= $(MSTACK), "sw/forth: too small a stack")' >> $@

$(MBUILD)/forth.elf: $(addprefix $(MBUILD)/,$(OURS)) $(MBUILD)/soc.ld FORCE
	$(call kernel,$(MBUILD),)
	$(call LINK,$(MBUILD)) -T $(MBUILD)/soc.ld -lgcc -o $@
	$(SIZE)

clean:
	rm -rf $(MBUILD) $(UBUILD)

-include $(wildcard $(UBUILD)/*.d $(MBUILD)/*.d)

.PHONY: all clean umode machine FORCE
