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

DEFINES := -DESCAPEMENT_EDF -DESCAPEMENT_WINDOWS -DESCAPEMENT_FPGA
INCLUDE := -I $(HERE) -I $(SIM) -I $(HDL)
# A marker in place of .SHELLSTATUS, which macOS's make 3.81 does not have.
TOP_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles top.f || echo LISTFILES-FAILED)
SOC_SRC := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles soc.f || echo LISTFILES-FAILED)
ifneq ($(filter LISTFILES-FAILED,$(TOP_SRC) $(SOC_SRC)),)
$(error tools/listfiles failed on $(HERE)/top.f or soc.f)
endif
HEADERS := $(wildcard $(HDL)/*.vh) $(SIM)/config_rp2350.vh
CXXRTL  := $(shell yosys-config --datdir)/include/backends/cxxrtl/runtime

all: $(OUT)/top.bit

$(OUT)/top.json: $(TOP_SRC) $(HEADERS) $(HERE)/top.f $(HERE)/soc.f $(BRD)/board.mk
	mkdir -p $(OUT)
	$(BIN)/yosys -q -l $(OUT)/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) \
		$(TOP_SRC); chparam -set LED_ON $(LED_ON) top; synth_ecp5 -top top -json $@'

$(OUT)/top.config: $(OUT)/top.json $(BRD)/$(BOARD).lpf
	$(BIN)/nextpnr-ecp5 $(NEXTPNR_ARGS) --json $< --lpf $(BRD)/$(BOARD).lpf \
		--textcfg $@ --log $(OUT)/nextpnr.log

$(OUT)/top.bit: $(OUT)/top.config
	$(BIN)/ecppack --compress $< $@

prog: $(OUT)/top.bit
	$(BIN)/openFPGALoader -b $(LOADER_BOARD) $<

# The SoC simulated by CXXRTL, the debug module idle.
$(HERE)/build-sim/dut.cpp: $(SOC_SRC) $(HEADERS) $(HERE)/soc.f
	mkdir -p $(HERE)/build-sim
	yosys -q -l $(HERE)/build-sim/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) \
		$(SOC_SRC); chparam -set DTM "NONE" soc; hierarchy -top soc; write_cxxrtl $@'

$(HERE)/build-sim/soc_sim: $(HERE)/build-sim/dut.cpp $(HERE)/soc_sim.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-sim $(HERE)/soc_sim.cpp -o $@

sim: $(HERE)/build-sim/soc_sim

clean:
	rm -rf $(HERE)/build-*

.PHONY: all prog sim clean
