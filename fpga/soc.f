# The SoC without its board: soc_sim.cpp simulates it, top.f adds the board.
file soc.v
file soc_sram.v
file soc_uart.v
file soc_i2c.v
file soc_chip.v
file soc_watchdog.v
file soc_timer.v
file soc_sio.v
list $HDL/hazard3.f
list $HDL/debug/dm/hazard3_dm.f
file $HDL/debug/cdc/hazard3_reset_sync.v
