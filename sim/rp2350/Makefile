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

all: $(HERE)/tb $(HERE)/tb-edf $(HERE)/tb-edfw

$(HERE)/build/dut.cpp: $(SOURCES) $(HEADERS) $(HERE)/tb.f $(ROOT)/tools/listfiles
	mkdir -p $(HERE)/build
	yosys -q -l $(HERE)/build/yosys.log -p 'read_verilog -I $(HERE) -I $(HDL) $(SOURCES); hierarchy -top tb; write_cxxrtl $@'

$(HERE)/tb: $(HERE)/build/dut.cpp $(HERE)/tb.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build $(HERE)/tb.cpp -o $@

# The same core with escapement-core's scheduler, Xh3edf (docs/edf.md), and its
# deadline-monotonic priorities, which software turns on.
$(HERE)/build-edf/dut.cpp: $(SOURCES) $(HEADERS) $(HERE)/tb.f $(ROOT)/tools/listfiles
	mkdir -p $(HERE)/build-edf
	yosys -q -l $(HERE)/build-edf/yosys.log -p 'read_verilog -DESCAPEMENT_EDF -DESCAPEMENT_DM -I $(HERE) -I $(HDL) $(SOURCES); hierarchy -top tb; write_cxxrtl $@'

$(HERE)/tb-edf: $(HERE)/build-edf/dut.cpp $(HERE)/tb.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-edf $(HERE)/tb.cpp -o $@

# With its windows of registers too, as the SoC's cores.
$(HERE)/build-edfw/dut.cpp: $(SOURCES) $(HEADERS) $(HERE)/tb.f $(ROOT)/tools/listfiles
	mkdir -p $(HERE)/build-edfw
	yosys -q -l $(HERE)/build-edfw/yosys.log -p 'read_verilog -DESCAPEMENT_EDF -DESCAPEMENT_DM -DESCAPEMENT_WINDOWS -I $(HERE) -I $(HDL) $(SOURCES); hierarchy -top tb; write_cxxrtl $@'

$(HERE)/tb-edfw: $(HERE)/build-edfw/dut.cpp $(HERE)/tb.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-edfw $(HERE)/tb.cpp -o $@

# With its (m,k)-firm tasks besides (docs/mk-firm.md), not built by default.
$(HERE)/build-edfmk/dut.cpp: $(SOURCES) $(HEADERS) $(HERE)/tb.f $(ROOT)/tools/listfiles
	mkdir -p $(HERE)/build-edfmk
	yosys -q -l $(HERE)/build-edfmk/yosys.log -p 'read_verilog -DESCAPEMENT_EDF -DESCAPEMENT_DM -DESCAPEMENT_MK -DESCAPEMENT_WINDOWS -I $(HERE) -I $(HDL) $(SOURCES); hierarchy -top tb; write_cxxrtl $@'

$(HERE)/tb-edfmk: $(HERE)/build-edfmk/dut.cpp $(HERE)/tb.cpp
	$(CXX) -O3 -std=c++17 -w -I $(CXXRTL) -I $(HERE)/build-edfmk $(HERE)/tb.cpp -o $@

tb: $(HERE)/tb
tb-edf: $(HERE)/tb-edf
tb-edfw: $(HERE)/tb-edfw
tb-edfmk: $(HERE)/tb-edfmk

clean:
	rm -rf $(HERE)/build $(HERE)/tb $(HERE)/build-edf $(HERE)/tb-edf $(HERE)/build-edfw \
		$(HERE)/tb-edfw $(HERE)/build-edfmk $(HERE)/tb-edfmk

.PHONY: all tb tb-edf tb-edfw tb-edfmk clean
