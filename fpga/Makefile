# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The SoC on a board (README.md here). BOARD is a directory here, ulx3s by default.
#
#   make                       # build-BOARD/top.bit, the bitstream
#   make prog                  # load it into the FPGA (lost at power off)
#   make passthru-prog         # the USB port wired to the ESP32 instead (esp32/README.md)
#   make sim                   # build-sim/soc_sim, the SoC simulated, the same on any board
#
# The core is Hazard3 as on the RP2350 with Xh3edf, its deadline-monotonic priorities and
# (m,k)-firm slots, which software turns on, and the register windows: the configuration
# of sim/rp2350's tb-edfw, its register file without a reset. The tools come from the OSS
# CAD Suite, in OSS_CAD.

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

DEFINES := -DESCAPEMENT_EDF -DESCAPEMENT_DM -DESCAPEMENT_MK -DESCAPEMENT_WINDOWS \
           -DESCAPEMENT_FPGA -DSOC_KHZ=$(SOC_KHZ)
GEN     := $(HERE)/build-gen
INCLUDE := -I $(HERE) -I $(GEN) -I $(SIM) -I $(HDL)
# A marker in place of .SHELLSTATUS, which macOS's make 3.81 does not have.
TOP_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles top.f || echo LISTFILES-FAILED)
SOC_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles soc.f || echo LISTFILES-FAILED)
ifneq ($(filter LISTFILES-FAILED,$(TOP_SRC) $(SOC_SRC)),)
$(error tools/listfiles failed on $(HERE)/top.f or soc.f)
endif
HEADERS := $(wildcard $(HDL)/*.vh) $(SIM)/config_rp2350.vh $(HERE)/rom.vh \
           $(GEN)/soc_config_inst.vh
CXXRTL  := $(shell yosys-config --datdir)/include/backends/cxxrtl/runtime
# What yosys does with each design, whose options files below make it again when it changes.
TOP_SYNTH := chparam -set LED_ON $(LED_ON) top; synth_ecp5 -top top -json
PACK_ARGS := --compress --freq 38.8
SIM_SYNTH := chparam -set DTM "NONE" soc; hierarchy -top soc; write_cxxrtl -header
SIM_CXX   := -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-sim

all: $(OUT)/top.bit

# The cores' parameters: Hazard3's own, but for their reset vector, the ROM's at 0. The
# substitution must take, and change that one line. Rewritten only when it changes: the
# simulated design, long to compile, is made again after it.
$(GEN)/soc_config_inst.vh: $(HDL)/hazard3_config_inst.vh Makefile
	mkdir -p $(GEN)
	sed 's/^\.RESET_VECTOR *(RESET_VECTOR),$$/.RESET_VECTOR        (32'"'"'h00000000),/' $< > $@.new
	test "$$(diff $< $@.new | grep -c '^[<>]')" = 2 || \
		{ echo "$<: its RESET_VECTOR line is not the one expected" >&2; exit 1; }
	cmp -s $@.new $@ || cp $@.new $@

# The clock the last build was for (clock.mk), rewritten only when it changes, so that a
# change rebuilds what depends on it and nothing else does.
$(GEN)/soc_khz: FORCE
	mkdir -p $(GEN)
	echo $(SOC_KHZ) | cmp -s - $@ || echo $(SOC_KHZ) > $@

# The options of the last build of each design, rewritten likewise.
$(OUT)/options: FORCE
	mkdir -p $(OUT)
	echo '$(DEFINES) $(INCLUDE) $(TOP_SYNTH) $(NEXTPNR_ARGS) $(PACK_ARGS)' | cmp -s - $@ || \
		echo '$(DEFINES) $(INCLUDE) $(TOP_SYNTH) $(NEXTPNR_ARGS) $(PACK_ARGS)' > $@
$(HERE)/build-sim/options: FORCE
	mkdir -p $(HERE)/build-sim
	echo '$(DEFINES) $(INCLUDE) $(SIM_SYNTH) $(SIM_CXX)' | cmp -s - $@ || \
		echo '$(DEFINES) $(INCLUDE) $(SIM_SYNTH) $(SIM_CXX)' > $@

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

$(OUT)/top.json: $(TOP_SRC) $(HEADERS) $(HERE)/top.f $(HERE)/soc.f $(BRD)/board.mk \
		$(OUT)/options
	$(BIN)/yosys -q -l $(OUT)/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) $(TOP_SRC)' \
		-p '$(TOP_SYNTH) $@'

$(OUT)/top.config: $(OUT)/top.json $(BRD)/$(BOARD).lpf
	$(BIN)/nextpnr-ecp5 $(NEXTPNR_ARGS) --json $< --lpf $(BRD)/$(BOARD).lpf \
		--textcfg $@ --log $(OUT)/nextpnr.log

$(OUT)/top.bit: $(OUT)/top.config
	$(BIN)/ecppack $(PACK_ARGS) $< $@

prog: $(OUT)/top.bit
	$(BIN)/openFPGALoader -b $(LOADER_BOARD) $<

# Not the SoC: the ESP32's serial port on the USB's, for a ULX3S v3.1.x.
PASS := $(OUT)/passthru
$(PASS).bit: $(BRD)/passthru.v $(BRD)/passthru.lpf $(BRD)/board.mk $(HERE)/Makefile
	mkdir -p $(OUT)
	$(BIN)/yosys -q -p 'read_verilog $<; synth_ecp5 -top passthru -json $(PASS).json'
	$(BIN)/nextpnr-ecp5 -q $(NEXTPNR_ARGS) --json $(PASS).json --lpf $(BRD)/passthru.lpf \
		--textcfg $(PASS).config --log $(PASS).log
	$(BIN)/ecppack $(PACK_ARGS) $(PASS).config $@

passthru: $(PASS).bit

passthru-prog: $(PASS).bit
	$(BIN)/openFPGALoader -b $(LOADER_BOARD) $<

# The SoC simulated by CXXRTL, the debug module idle. The design, long to compile, is
# an object of its own: a change of soc_sim.cpp alone compiles in seconds.
$(HERE)/build-sim/dut.cpp: $(SOC_SRC) $(HEADERS) $(HERE)/soc.f $(HERE)/build-sim/options
	yosys -q -l $(HERE)/build-sim/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) $(SOC_SRC)' \
		-p '$(SIM_SYNTH) $@'

$(HERE)/build-sim/dut.o: $(HERE)/build-sim/dut.cpp
	$(CXX) $(SIM_CXX) -c $< -o $@

$(HERE)/build-sim/soc_sim: $(HERE)/build-sim/dut.o $(HERE)/soc_sim.cpp
	$(CXX) $(SIM_CXX) -DSOC_KHZ=$(SOC_KHZ) $(HERE)/soc_sim.cpp $< -o $@

sim: $(HERE)/build-sim/soc_sim

clean:
	rm -rf $(HERE)/build-*

# The benches of the blocks the two cores share, of the UART, of the console's two lines,
# of the microsecond, of the pins' interrupts, the PWM and SPI, of the flash's and the SDRAM's controllers against
# models of the board's parts, and of the EDF unit while the debugger halts the core
# (sim/unit/tb_edf_halt.v), when EDFCFG clears a slot's releases (tb_edf_clear.v),
# under deadline-monotonic priorities (tb_edf_dm.v) and with (m,k)-firm slots
# (tb_edf_mk.v), under Icarus Verilog: each prints "ok" or its first differences, and fails on one.
# A bench passes if it exits 0 and its last line is "ok": a $finish met early, or the end
# of its events, exits 0 too.
RUN_BENCH = if $(BIN)/vvp -n $(HERE)/build-test/$(1) > $(HERE)/build-test/$(1).log && \
	tail -1 $(HERE)/build-test/$(1).log | grep -qx ok; then echo "$(1): ok"; \
	else echo "$(1): FAILED"; tail -12 $(HERE)/build-test/$(1).log; exit 1; fi
test:
	mkdir -p $(HERE)/build-test
	set -e; for b in sram sio arbiter monitor live1 uart link ticks io pwm spi qmi sdram; do \
		case $$b in monitor) v="monitor sram";; live1) v="sram arbiter";; *) v=$$b;; esac; \
		case $$b in qmi) x=$(HERE)/test/spi_flash.v;; sdram) x=$(HERE)/test/sdr_sdram.v;; \
			*) x=;; esac; \
		$(BIN)/iverilog -g2005 -o $(HERE)/build-test/tb_$$b $(HERE)/test/tb_$$b.v $$x \
			$$(for m in $$v; do echo $(HERE)/soc_$$m.v; done); \
		$(call RUN_BENCH,tb_$$b); \
	done
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_halt \
		$(HERE)/../sim/unit/tb_edf_halt.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(call RUN_BENCH,tb_edf_halt)
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_clear \
		$(HERE)/../sim/unit/tb_edf_clear.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(call RUN_BENCH,tb_edf_clear)
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_dm \
		$(HERE)/../sim/unit/tb_edf_dm.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(call RUN_BENCH,tb_edf_dm)
	$(BIN)/iverilog -g2005 -I $(HERE)/../hazard3/hdl -o $(HERE)/build-test/tb_edf_mk \
		$(HERE)/../sim/unit/tb_edf_mk.v $(HERE)/../hazard3/hdl/hazard3_edf.v
	$(call RUN_BENCH,tb_edf_mk)

.PHONY: all prog passthru passthru-prog sim rom test clean FORCE
