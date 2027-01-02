# Simulation

Three directories, for three purposes:

| Directory | What | Page |
|---|---|---|
| [`rp2350/`](rp2350) | The bench: one core configured as the RP2350's, on a model of the chip's bus and peripherals, simulated with CXXRTL. It measures latencies and runs the scheduler's checks. | [rp2350/README.md](rp2350/README.md) |
| [`unit/`](unit) | `tb_edf_halt.v`: the scheduler unit alone under Icarus Verilog, with its `halted` input driven, to check that the time and the counts stop while a debugger halts the core. `tb_edf_clear.v`: the same unit, a slot's releases cleared by `EDFCFG`. `tb_edf_dm.v`: the same unit under deadline-monotonic priorities. `tb_edf_mk.v`: the same unit with its (m,k)-firm slots. `make -C fpga test` runs the four. `tb_edf_script.v`: the unit under a script of Escapement's model of it, which `tools/xh3edf_replay.sh` runs; `xh3edf/` holds two of this repository's. | [docs/verification.md](../docs/verification.md#the-unit-under-a-debuggers-halt), [the model's scripts](../docs/verification.md#escapements-model-of-the-unit) |
| [`fmax/`](fmax) | `fmax_top.v`: a wrapper that brings the core's ports to two pins, so that it can be placed and routed alone on an FPGA to time it. `tools/fmax.sh` uses it. | [docs/results.md](../docs/results.md#cost) |

The SoC has its own simulation, `fpga/build-sim/soc_sim`
([fpga/README.md](../fpga/README.md#the-simulated-soc)).
