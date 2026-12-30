# ULX3S v3.x with an LFE5U-85F; its USB port programs and debugs it.
# Not every seed routes, nor did the default, which is not seed 1 (docs/results.md, "The
# router"): when the arcs left no longer fall, change it.
NEXTPNR_ARGS := --85k --package CABGA381 --speed 6 --seed 2
LED_ON       := 1
LOADER_BOARD := ulx3s
