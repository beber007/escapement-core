# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The bench of one Hazard3 core as on the RP2350: make, then ./tb IMAGE.elf, an image of
# Escapement built with ARCH=riscv (Examples/pico2 there).

HERE    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT    := $(abspath $(HERE)/../..)
HDL     := $(ROOT)/hazard3/hdl
# A marker in place of .SHELLSTATUS, which macOS's make 3.81 does not have.
SOURCES := $(shell cd $(HERE) && HDL=$(HDL) $(ROOT)/tools/listfiles tb.f || echo LISTFILES-FAILED)
ifneq ($(filter LISTFILES-FAILED,$(SOURCES)),)
$(error tools/listfiles failed on $(HERE)/tb.f)
endif
HEADERS := $(wildcard $(HDL)/*.vh) $(HERE)/config_rp2350.vh
CXXRTL  := $(shell yosys-config --datdir)/include/backends/cxxrtl/runtime

all: $(HERE)/tb

$(HERE)/build/dut.cpp: $(SOURCES) $(HEADERS) $(HERE)/tb.f $(ROOT)/tools/listfiles
	mkdir -p $(HERE)/build
	yosys -q -l $(HERE)/build/yosys.log -p 'read_verilog -I $(HERE) -I $(HDL) $(SOURCES); hierarchy -top tb; write_cxxrtl $@'

$(HERE)/tb: $(HERE)/build/dut.cpp $(HERE)/tb.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build $(HERE)/tb.cpp -o $@

tb: $(HERE)/tb

clean:
	rm -rf $(HERE)/build $(HERE)/tb

.PHONY: all tb clean
