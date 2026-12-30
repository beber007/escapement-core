# The SoC on a board with an ECP5.
file top.v
file soc_link.v
file build-gen/soc_pll.v
list soc.f
# The JTAG transport through the ECP5's TAP, which exists only on an ECP5.
list $HDL/debug/dtm/hazard3_ecp5_jtag_dtm.f
