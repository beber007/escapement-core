# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Images for Xh3edf, run by sim/rp2350/tb-edf: make ESCAPEMENT=<a checkout of Escapement>.
# LatencyEDF.elf is Escapement's LatencyPico2.c built against this kernel, unchanged.

ESCAPEMENT ?= $(HOME)/projects/escapement
include ../deps.mk
PICO2      := $(ESCAPEMENT)/Escapement/CORTEX-Mx/RP2350/Examples/pico2
RV         ?= riscv64-elf-
CC         := $(RV)gcc
ARCH       := -march=rv32ima_zicsr_zifencei_zba_zbb_zbs_zca_zcb -mabi=ilp32 -mstrict-align
CFLAGS     := $(ARCH) -O2 -g -ffreestanding -nostdlib -Wall -I.
KERNEL     := edf_a.S edf.c
BUILD      ?= build
CFLAGS     += $(EXTRA)
DEPS       := $(KERNEL) edf.h kernel.h edf.ld Makefile

all: $(BUILD)/LatencyEDF.elf $(BUILD)/CheckEDF.elf $(BUILD)/LatencyEDFW.elf $(BUILD)/CheckEDFW.elf \
     $(BUILD)/LatencyTick.elf $(BUILD)/LatencyTickW.elf $(BUILD)/LatencyTickWL.elf $(BUILD)/CheckEDFWL.elf \
     $(BUILD)/CheckTies.elf $(BUILD)/CheckTiesStrict.elf $(BUILD)/CheckTBS.elf $(BUILD)/CheckTBSWL.elf \
     $(BUILD)/CheckDM.elf $(BUILD)/CheckDML.elf $(BUILD)/CheckDMW.elf $(BUILD)/CheckDMWL.elf \
     $(BUILD)/CheckOverrun.elf $(BUILD)/CheckOverrunW.elf $(BUILD)/CheckOverrunStop.elf \
     $(BUILD)/CheckBudget.elf $(BUILD)/CheckBudgetW.elf $(BUILD)/CheckBudgetWL.elf \
     $(BUILD)/UmodeCheck.elf $(BUILD)/CheckUser.elf firm

# Escapement's LatencyPico2.c, unchanged, over this kernel: the Escapement.h it includes.
$(BUILD)/Escapement.h: Makefile
	mkdir -p $(BUILD)
	echo '#include "kernel.h"' > $@

$(BUILD)/LatencyEDF.elf: $(PICO2)/LatencyPico2.c $(BUILD)/Escapement.h $(DEPS)
	$(CC) $(CFLAGS) -I$(BUILD) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckEDF.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# The same for a core with windows of registers too, run by sim/rp2350/tb-edfw.
$(BUILD)/LatencyEDFW.elf: $(PICO2)/LatencyPico2.c $(BUILD)/Escapement.h $(DEPS)
	$(CC) $(CFLAGS) -I$(BUILD) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckEDFW.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

# Timed from the tick of the arrival: without windows, with, and with windows and the
# release one tick early (EDF_LEAD).
$(BUILD)/LatencyTick.elf: LatencyTick.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/LatencyTickW.elf: LatencyTick.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/LatencyTickWL.elf: LatencyTick.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckEDFWL.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

# Two tasks whose deadlines fall equal while one runs (CheckEDF.c, CHECK_TIES): the
# arrival preempts, as in Escapement, or with EDF_TIES_STRICT does not.
$(BUILD)/CheckTies.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_TIES -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckTiesStrict.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_TIES -DEDF_TIES_STRICT -T edf.ld $(KERNEL) $< -o $@

# Two event-driven tasks that share the total bandwidth server (CheckEDF.c, CHECK_TBS);
# with windows and early releases too, which an event-driven task must not wait for.
$(BUILD)/CheckTBS.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_TBS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckTBSWL.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_TBS -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

# Deadline-monotonic priorities (CheckEDF.c, CHECK_DM), for a core with EDF_DM, as the
# SoC's; with early releases, with windows, and with both.
$(BUILD)/CheckDM.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_DM -DEDF_DM -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckDML.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_DM -DEDF_DM -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckDMW.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_DM -DEDF_DM -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckDMWL.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_DM -DEDF_DM -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

# (m,k)-firm tasks (CheckEDF.c, CHECK_MK), for a core with EDF_MK, which neither the
# bench nor the SoC is by default (sim/rp2350/Makefile, edfmk): under EDF, without windows
# and with, and under deadline-monotonic priorities; CheckMKQuiet, late in a run, with an
# event-driven task never released; the others, for the
# cases CheckEDF.c gives.
firm: $(BUILD)/CheckMK.elf $(BUILD)/CheckMKW.elf $(BUILD)/CheckMKDMW.elf \
      $(BUILD)/CheckMKQuiet.elf $(BUILD)/CheckMKFull.elf $(BUILD)/CheckMKLater.elf \
      $(BUILD)/CheckMKOrder.elf $(BUILD)/CheckMargin.elf
$(BUILD)/CheckMK.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DEDF_MK -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKW.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DEDF_MK -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKDMW.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DEDF_MK -DEDF_DM -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKQuiet.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DCHECK_QUIET -DEDF_TIME0=0x80000000u -DEDF_MK -DEDF_DM \
		-DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKFull.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DCHECK_FULL -DEDF_MK -UEDF_TICK_CYCLES \
		-DEDF_TICK_CYCLES=80 -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKLater.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DCHECK_LATER -DEDF_MK -DEDF_DM -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckMKOrder.elf: CheckEDF.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_MK -DCHECK_ORDER -DEDF_MK -DEDF_DM -T edf.ld $(KERNEL) $< -o $@

# The margin of their admission test, with a tick short enough to need it (CheckMargin.c).
$(BUILD)/CheckMargin.elf: CheckMargin.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_MK -UEDF_TICK_CYCLES -DEDF_TICK_CYCLES=10 -T edf.ld $(KERNEL) $< -o $@

# Overruns, as Escapement handles them (CheckOverrun.c): the hook going on, without and
# with windows, and stopping the system.
$(BUILD)/CheckOverrun.elf: CheckOverrun.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckOverrunW.elf: CheckOverrun.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckOverrunStop.elf: CheckOverrun.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCHECK_STOP -T edf.ld $(KERNEL) $< -o $@

# Budgets (CheckBudget.c): without windows, with, and with windows and early releases.
$(BUILD)/CheckBudget.elf: CheckBudget.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckBudgetW.elf: CheckBudget.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/CheckBudgetWL.elf: CheckBudget.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_LEAD=1 -T edf.ld $(KERNEL) $< -o $@

# The same images for the board's SoC, whose SRAM is 64 KiB (fpga/): the stack starts at
# its top, and a tick is clock.mk's, 8 us, 150 cycles of 18.75 MHz unless set there.
include ../../fpga/clock.mk
fpga:
	$(MAKE) BUILD=build-fpga EXTRA="-Wl,--defsym=__sram_size=0x10000 \
		-DEDF_TICK_CYCLES=$(EDF_TICK_CYCLES) -DSOC_KHZ=$(SOC_KHZ)u" \
		all build-fpga/UartEcho.elf build-fpga/I2cCheck.elf build-fpga/GpioCheck.elf build-fpga/PwmCheck.elf build-fpga/SpiCheck.elf build-fpga/PmpCheck.elf build-fpga/UmodeCheck.elf build-fpga/UpmpCheck.elf build-fpga/MaskCheck.elf build-fpga/SoakEDF.elf \
		build-fpga/SoakEDFSim.elf build-fpga/SoakEDFHang.elf build-fpga/SoakEDFForce.elf \
		build-fpga/MemCheck.elf build-fpga/MemAll.elf build-fpga/MemDual.elf build-fpga/DeviceTask.elf \
		build-fpga/DeviceTaskW.elf $(if $(FLASH_IMAGE),build-fpga/FlashWrite.elf)

# The console, on the SoC's UART: for the SoC only.
$(BUILD)/UartEcho.elf: UartEcho.c uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/I2cCheck.elf: I2cCheck.c uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/MemCheck.elf: MemCheck.c uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/MemDual.elf: MemDual.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/MemAll.elf: MemCheck.c uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DSTRIDE=1 -T edf.ld $(KERNEL) $< -o $@

# A boot image of tools/mkflash.py, built in, for the board's flash (FlashWrite.c):
# built each time, as another FLASH_IMAGE may be older than the last one.
$(BUILD)/FlashWrite.elf: FlashWrite.c $(FLASH_IMAGE) $(DEPS) FORCE
	@test -n "$(FLASH_IMAGE)" || { echo "FlashWrite: give FLASH_IMAGE=file"; exit 1; }
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DFLASH_IMAGE='"$(abspath $(FLASH_IMAGE))"' -T edf.ld $(KERNEL) $< -o $@

# The pins' interrupts, the PWM and SPI0, each from an image without the kernel, with
# its own trap handler (io.h): for the SoC only.
$(BUILD)/GpioCheck.elf: GpioCheck.c io.h uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/PwmCheck.elf: PwmCheck.c io.h uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/SpiCheck.elf: SpiCheck.c io.h uart.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# A pin's edge that releases a task of the kernel (EDF_DEVICES): without windows and
# with them. For the SoC only.
$(BUILD)/DeviceTask.elf: DeviceTask.c io.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_DEVICES -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/DeviceTaskW.elf: DeviceTask.c io.h $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_DEVICES -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

# U-mode tasks, the kernel's side (docs/umode.md, edf_a.S with EDF_UMODE): tb-edfw.
$(BUILD)/CheckUser.elf: CheckUser.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -DEDF_UMODE -T edf.ld $(KERNEL) $< -o $@

# The core's side of U-mode (docs/umode.md): MWINDOWS.KEEP, the ecall from U-mode,
# the windows' overflow, Xh3irq's context. For tb-edfw and the SoC.
$(BUILD)/UmodeCheck.elf: UmodeCheck.S $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# An image whose masked sections are known, for soc_sim --masking: for the SoC only.
$(BUILD)/MaskCheck.elf: MaskCheck.S $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# What U-mode may do on the SoC, the PMP set as the Forth's was until 2026-12-17
# (docs/umode.md): for the SoC only, whose PMP has regions 8 to 10 off.
$(BUILD)/UpmpCheck.elf: UpmpCheck.S $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# The PMP's refusals, as Escapement's stack guard makes them: for the SoC only.
$(BUILD)/PmpCheck.elf: PmpCheck.c $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -T edf.ld $(KERNEL) $< -o $@

# The SoC's endurance and its watchdog (SoakEDF.c): a second of 1 s for the board, of
# 4000 ticks, 32 ms, for the simulation; a task that hangs, interrupts off; a reset through TRIGGER.
SOAK_DEPS := SoakEDF.c watchdog.h $(DEPS)
SIM_SECOND := -DSOAK_SECOND=4000

$(BUILD)/SoakEDF.elf: $(SOAK_DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/SoakEDFSim.elf: $(SOAK_DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS $(SIM_SECOND) -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/SoakEDFHang.elf: $(SOAK_DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS $(SIM_SECOND) -DSOAK_HANG -T edf.ld $(KERNEL) $< -o $@

$(BUILD)/SoakEDFForce.elf: $(SOAK_DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DEDF_WINDOWS $(SIM_SECOND) -DSOAK_FORCE -T edf.ld $(KERNEL) $< -o $@

# Escapement's own port to the RP2350's Hazard3, not this kernel, for the board's SoC:
# its examples built by its Makefile, unchanged, into build-port/, linked to the SoC's
# 64 KiB of SRAM. The SoC answers what they reach of the RP2350 (fpga/README.md).
# PORT_KERNEL=SOFT builds its soft kernel instead, into build-port-soft/, and
# PORT_KERNEL=XH3EDF its kernel on Xh3edf, into build-port-xh3edf/: KERNEL is this
# Makefile's own sources. All of it is built each time (-B): Escapement's Makefile goes
# by dates, and would keep the images of another checkout.
PORT_KERNEL ?=
PORT_B      := build-port$(if $(PORT_KERNEL),-$(shell echo $(PORT_KERNEL) | tr A-Z a-z))
port: build-port/soc.ld
	$(MAKE) -B -C $(PICO2) ARCH=riscv RISCV_CROSS_COMPILE=$(RV) \
		$(if $(PORT_KERNEL),KERNEL=$(PORT_KERNEL)) \
		B=$(abspath $(PORT_B)) LINKERFILE=$(abspath build-port/soc.ld)

build-port/soc.ld: $(ESCAPEMENT)/Escapement/RISC-V/RP2350/RP2350_SRAM.ld Makefile
	mkdir -p build-port
	sed 's/LENGTH = 520K/LENGTH = 64K/' $< > $@
	grep -q 'LENGTH = 64K' $@ || \
		{ rm -f $@; echo "$<: no LENGTH = 520K to cut" >&2; exit 1; }

# Escapement's target for this core: its port on Xh3edf, once the unit it is written for
# is found to be this one.
target:
	python3 -I ../../tools/check_target.py $(ESCAPEMENT)
	$(MAKE) port PORT_KERNEL=XH3EDF

# CheckEDF.c and CheckOverrun.c over that kernel (target.h), for the SoC, into
# build-checks/, without the windows and, their name ending in W, with them. The kernel
# and its port are the objects each image of Escapement's Makefile links, built by it.
PORT_OBJS := Escapement_RamEntry_rv.o Escapement_RISCV.o Escapement_Port.o \
             Escapement_Xh3edf_a.o Escapement_Xh3edf.o Escapement_Atomic_rv.o \
             Escapement_Interrupts.o Escapement_Xh3edf_Timer.o Escapement_Processor.o \
             EscapementHardXh3edf.o
E         := $(ESCAPEMENT)/Escapement
TFLAGS    := $(ARCH) -O2 -g -std=gnu99 -ffreestanding -nostdlib -Wall -fwrapv \
             -DESCAPEMENT_VERSION_HARD_XH3EDF -I$(PICO2) -I$(E)/CORTEX-Mx/RP2350 \
             -I$(E)/RISC-V -I$(E)/CORTEX-Mx -I$(E)
checks: build-port/soc.ld
	for w in "" W; do \
	  o=$(abspath build-checks)/kernel$$w; f=$${w:+-DESCAPEMENT_WINDOWS}; \
	  $(MAKE) -B -C $(PICO2) ARCH=riscv RISCV_CROSS_COMPILE=$(RV) KERNEL=XH3EDF \
	    WINDOWS=$${w:+1} B=$$o $(addprefix $$o/,$(PORT_OBJS)) || exit 1; \
	  for i in EDF:CheckEDF TBS:CheckEDF:-DCHECK_TBS Ties:CheckEDF:-DCHECK_TIES \
	           Overrun:CheckOverrun OverrunStop:CheckOverrun:-DCHECK_STOP; do \
	    n=$${i%%:*}; s=$${i#*:}; d=$${s#*:}; s=$${s%%:*}; [ "$$d" = "$$s" ] && d=; \
	    $(CC) $(TFLAGS) $$f $$d -Wl,--gc-sections -T build-port/soc.ld $$s.c \
	      $(addprefix $$o/,$(PORT_OBJS)) -lgcc -o build-checks/Check$$n$$w.elf || exit 1; \
	  done; \
	done

# CheckMK over that kernel with its (m,k)-firm tasks, FIRM=1 of an Escapement that has
# it, for tb-edfmk, into build-checks/: under EDF, then under deadline-monotonic
# priorities, each without the windows and with them. Then CheckMKFull, CheckMKLater
# and CheckMKOrder.
firm-checks:
	for n in MK MKW MKDM MKDMW MKFull MKDMLater MKDMOrder; do \
	  f=; m=; \
	  case $$n in *Full) f="-DCHECK_FULL";; *Later) f="-DCHECK_LATER";; \
	    *Order) f="-DCHECK_ORDER";; esac; \
	  case $$n in *W) f="$$f -DESCAPEMENT_WINDOWS"; m="WINDOWS=1";; esac; \
	  case $$n in MKDM*) m="$$m SCHEDULER=DEADLINE_MONOTONIC_SCHEDULING"; \
	    f="$$f -DSCHEDULER_REAL_TIME_MODE=DEADLINE_MONOTONIC_SCHEDULING";; esac; \
	  o=$(abspath build-checks)/kernel$$n; \
	  $(MAKE) -B -C $(PICO2) ARCH=riscv RISCV_CROSS_COMPILE=$(RV) KERNEL=XH3EDF FIRM=1 \
	    $$m B=$$o $(addprefix $$o/,$(PORT_OBJS)) || exit 1; \
	  $(CC) $(TFLAGS) -DESCAPEMENT_FIRM -DCHECK_MK $$f -Wl,--gc-sections \
	    -T $(E)/RISC-V/RP2350/RP2350_SRAM.ld CheckEDF.c \
	    $(addprefix $$o/,$(PORT_OBJS)) -lgcc -o build-checks/Check$$n.elf || exit 1; \
	done

clean:
	rm -rf build build-fpga build-port build-port-soft build-port-xh3edf build-checks

.PHONY: all firm fpga port target checks firm-checks clean

FORCE:
