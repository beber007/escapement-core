# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The SoC on a board (README.md here). BOARD is a directory here, ulx3s by default.
#
#   make                       # build-BOARD/top.bit, the bitstream
#   make prog                  # load it into the FPGA (lost at power off)
#   make sim                   # build-sim/soc_sim, the SoC simulated, the same on any board
#
# The core is Hazard3 as on the RP2350 with Xh3edf and the register windows, the
# configuration of sim/rp2350's tb-edfw, its register file without a reset. The tools
# come from the OSS CAD Suite, in OSS_CAD.

BOARD   ?= ulx3s
HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/..)
HDL     := $(ROOT)/hazard3/hdl
SIM     := $(ROOT)/sim/rp2350
OSS_CAD ?= $(HOME)/opt/oss-cad-suite-20261212
BIN     := $(OSS_CAD)/bin
BRD     := $(HERE)/$(BOARD)
OUT     := $(HERE)/build-$(BOARD)
include $(BRD)/board.mk
include $(HERE)/clock.mk

DEFINES := -DESCAPEMENT_EDF -DESCAPEMENT_WINDOWS -DESCAPEMENT_FPGA -DSOC_KHZ=$(SOC_KHZ)
GEN     := $(HERE)/build-gen
INCLUDE := -I $(HERE) -I $(GEN) -I $(SIM) -I $(HDL)
# A marker in place of .SHELLSTATUS, which macOS's make 3.81 does not have.
TOP_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles top.f || echo LISTFILES-FAILED)
SOC_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles soc.f || echo LISTFILES-FAILED)
ifneq ($(filter LISTFILES-FAILED,$(TOP_SRC) $(SOC_SRC)),)
$(error tools/listfiles failed on $(HERE)/top.f or soc.f)
endif
HEADERS := $(wildcard $(HDL)/*.vh) $(SIM)/config_rp2350.vh $(HERE)/rom.vh \
           $(GEN)/soc_config_inst.vh $(GEN)/soc_khz
CXXRTL  := $(shell yosys-config --datdir)/include/backends/cxxrtl/runtime

all: $(OUT)/top.bit

# The cores' parameters: Hazard3's own, but for their reset vector, the ROM's at 0. The
# substitution must take, and change that one line.
$(GEN)/soc_config_inst.vh: $(HDL)/hazard3_config_inst.vh Makefile
	mkdir -p $(GEN)
	sed 's/^\.RESET_VECTOR *(RESET_VECTOR),$$/.RESET_VECTOR        (32'"'"'h00000000),/' $< > $@
	test "$$(diff $< $@ | grep -c '^[<>]')" = 2 || \
		{ rm -f $@; echo "$<: its RESET_VECTOR line is not the one expected" >&2; exit 1; }

# The clock the last build was for (clock.mk), rewritten only when it changes, so that a
# change rebuilds what depends on it and nothing else does.
$(GEN)/soc_khz: FORCE
	mkdir -p $(GEN)
	echo $(SOC_KHZ) | cmp -s - $@ || echo $(SOC_KHZ) > $@

# The board's PLL, from its 25 MHz to the SoC's clock, which ecppll must reach exactly.
$(GEN)/soc_pll.v: $(GEN)/soc_khz
	$(BIN)/ecppll -i 25 -o $(SOC_MHZ) -n soc_pll -f $@ > $(GEN)/ecppll.log
	grep -qx 'clkout0 frequency: $(SOC_MHZ) MHz' $(GEN)/ecppll.log || \
		{ rm -f $@; echo "ecppll cannot make $(SOC_MHZ) MHz from 25:" >&2; cat $(GEN)/ecppll.log >&2; exit 1; }

# The cores' ROM, from rom.S. rom.vh is kept in the repository, so that the bitstream
# needs no RISC-V toolchain; make rom makes it again.
RV      ?= riscv64-elf-
rom:
	mkdir -p $(GEN)
	$(RV)as -march=rv32im_zicsr_zifencei -mabi=ilp32 -o $(GEN)/rom.o $(HERE)/rom.S
	$(RV)ld -m elf32lriscv -Ttext=0 -o $(GEN)/rom.elf $(GEN)/rom.o
	$(RV)objcopy -O binary $(GEN)/rom.elf $(GEN)/rom.bin
	$(ROOT)/tools/rom_vh.py $(GEN)/rom.bin 128 > $(HERE)/rom.vh

$(OUT)/top.json: $(TOP_SRC) $(HEADERS) $(HERE)/top.f $(HERE)/soc.f $(BRD)/board.mk
	mkdir -p $(OUT)
	$(BIN)/yosys -q -l $(OUT)/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) $(TOP_SRC)' \
		-p 'chparam -set LED_ON $(LED_ON) top; synth_ecp5 -top top -json $@'

$(OUT)/top.config: $(OUT)/top.json $(BRD)/$(BOARD).lpf
	$(BIN)/nextpnr-ecp5 $(NEXTPNR_ARGS) --json $< --lpf $(BRD)/$(BOARD).lpf \
		--textcfg $@ --log $(OUT)/nextpnr.log

$(OUT)/top.bit: $(OUT)/top.config
	$(BIN)/ecppack --compress --freq 38.8 $< $@

prog: $(OUT)/top.bit
	$(BIN)/openFPGALoader -b $(LOADER_BOARD) $<

# The SoC simulated by CXXRTL, the debug module idle.
$(HERE)/build-sim/dut.cpp: $(SOC_SRC) $(HEADERS) $(HERE)/soc.f
	mkdir -p $(HERE)/build-sim
	yosys -q -l $(HERE)/build-sim/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) $(SOC_SRC)' \
		-p 'chparam -set DTM "NONE" soc; hierarchy -top soc; write_cxxrtl $@'

$(HERE)/build-sim/soc_sim: $(HERE)/build-sim/dut.cpp $(HERE)/soc_sim.cpp
	$(CXX) -O3 -std=c++17 -w -DSOC_KHZ=$(SOC_KHZ) -I $(CXXRTL) -I $(HERE)/build-sim \
		$(HERE)/soc_sim.cpp -o $@

sim: $(HERE)/build-sim/soc_sim

clean:
	rm -rf $(HERE)/build-*

# The benches of the blocks the two cores share, of the UART, of the microsecond, of the
# pins' interrupts, the PWM and SPI, of the flash's and the SDRAM's controllers against
# models of the board's parts, and of the EDF unit while the debugger halts the core
# (sim/unit/tb_edf_halt.v) and when EDFCFG clears a slot's releases (tb_edf_clear.v), under
# Icarus Verilog: each prints "ok" or its first differences, and fails on one.
test:
	mkdir -p $(HERE)/build-test
	set -e; for b in sram sio arbiter monitor live1 uart ticks io pwm spi qmi sdram; do \
		case $$b in monitor) v="monitor sram";; live1) v="sram arbiter";; *) v=$$b;; esac; \
		case $$b in qmi) x=$(HERE)/test/spi_flash.v;; sdram) x=$(HERE)/test/sdr_sdram.v;; \
			*) x=;; esac; \
		$(BIN)/iverilog -g2005 -o $(HERE)/build-test/tb_$$b $(HERE)/test/tb_$$b.v $$x \
			$$(for m in $$v; do echo $(HERE)/soc_$$m.v; done); \
		$(BIN)/vvp -n $(HERE)/build-test/tb_$$b > $(HERE)/build-test/tb_$$b.log; \
		echo "tb_$$b: $$(tail -1 $(HERE)/build-test/tb_$$b.log)"; \
		tail -1 $(HERE)/build-test/tb_$$b.log | grep -qx ok; \
	done
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_halt \
		$(HERE)/../sim/unit/tb_edf_halt.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(BIN)/vvp -n $(HERE)/build-test/tb_edf_halt > $(HERE)/build-test/tb_edf_halt.log
	echo "tb_edf_halt: $$(tail -1 $(HERE)/build-test/tb_edf_halt.log)"
	tail -1 $(HERE)/build-test/tb_edf_halt.log | grep -qx ok
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_clear \
		$(HERE)/../sim/unit/tb_edf_clear.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(BIN)/vvp -n $(HERE)/build-test/tb_edf_clear > $(HERE)/build-test/tb_edf_clear.log
	echo "tb_edf_clear: $$(tail -1 $(HERE)/build-test/tb_edf_clear.log)"
	tail -1 $(HERE)/build-test/tb_edf_clear.log | grep -qx ok

.PHONY: all prog sim rom test clean FORCE
