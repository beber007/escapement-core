# The SoC without its board: soc_sim.cpp simulates it, top.f adds the board.
file soc.v
file soc_sram.v
file soc_uart.v
list $HDL/hazard3.f
list $HDL/debug/dm/hazard3_dm.f
file $HDL/debug/cdc/hazard3_reset_sync.v
