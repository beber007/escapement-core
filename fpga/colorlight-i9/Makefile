# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The SoC on a Colorlight i9 v7.2 (README.md here):
#
#   make OSS_CAD=~/opt/oss-cad-suite-20261212        # build/top.bit, the bitstream
#   make sim                                         # build/soc_sim, the SoC simulated
#   make prog                                        # load the bitstream, into SRAM
#
# The core is Hazard3 as on the RP2350 with Xh3edf and the register windows, the
# configuration of sim/rp2350's tb-edfw, its register file without a reset.

HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/../..)
HDL     := $(ROOT)/hazard3/hdl
SIM     := $(ROOT)/sim/rp2350
OSS_CAD ?= $(HOME)/opt/oss-cad-suite-20261212
BIN     := $(OSS_CAD)/bin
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

all: $(HERE)/build/top.bit

$(HERE)/build/top.json: $(TOP_SRC) $(HEADERS) $(HERE)/top.f $(HERE)/soc.f
	mkdir -p $(HERE)/build
	$(BIN)/yosys -q -l $(HERE)/build/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) \
		$(TOP_SRC); synth_ecp5 -top top -json $@'

$(HERE)/build/top.config: $(HERE)/build/top.json $(HERE)/colorlight-i9.lpf
	$(BIN)/nextpnr-ecp5 --45k --package CABGA381 --speed 6 --json $< \
		--lpf $(HERE)/colorlight-i9.lpf --textcfg $@ --log $(HERE)/build/nextpnr.log

$(HERE)/build/top.bit: $(HERE)/build/top.config
	$(BIN)/ecppack --compress $< $@

# The SoC simulated by CXXRTL, the debug module idle.
$(HERE)/build-sim/dut.cpp: $(SOC_SRC) $(HEADERS) $(HERE)/soc.f
	mkdir -p $(HERE)/build-sim
	yosys -q -l $(HERE)/build-sim/yosys.log -p 'read_verilog $(DEFINES) $(INCLUDE) \
		$(SOC_SRC); chparam -set DTM "NONE" soc; hierarchy -top soc; write_cxxrtl $@'

$(HERE)/build/soc_sim: $(HERE)/build-sim/dut.cpp $(HERE)/soc_sim.cpp
	mkdir -p $(HERE)/build
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-sim $(HERE)/soc_sim.cpp -o $@

sim: $(HERE)/build/soc_sim

# Into the FPGA's SRAM, lost at power off, through the extension board's CMSIS-DAP.
prog: $(HERE)/build/top.bit
	$(BIN)/openFPGALoader -b colorlight-i9 $<

clean:
	rm -rf $(HERE)/build $(HERE)/build-sim

.PHONY: all sim prog clean
