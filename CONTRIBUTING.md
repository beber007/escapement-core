# Contributing

escapement-core is a small research project. Issues and pull requests are welcome
on [GitHub](https://github.com/beber007/escapement-core); this page says what a
change needs to be checked.

## Before you start

[docs/getting-started.md](docs/getting-started.md) sets up the tools and the
simulators. [docs/architecture.md](docs/architecture.md) says where things are, and
[ROADMAP.md](ROADMAP.md) what is planned: for anything larger than a fix, open an
issue first.

## Checking a change

Which checks apply depends on what the change touches. None needs a board.

| Change to | Run |
|---|---|
| the unit or the windows (`hazard3/hdl`) | the schedule checks on the three variants of `CheckEDF`, and `CheckOverrun`, `CheckBudget`, `UmodeCheck`, `CheckUser`, `CheckMK` and its variants, `CheckMargin` ([docs/verification.md](docs/verification.md)); then `tools/edf_mutants.sh`, since a change to an expression can leave a mutant matching nothing, which the script reports as an error |
| the kernel (`sw/edf`) | the same checks, and the latency images: their figures are in [docs/results.md](docs/results.md) |
| the SoC (`fpga/`) | `make -C fpga test`, then the images on `soc_sim` and the checkers of `tools/` that apply ([fpga/README.md](fpga/README.md#tests)) |
| the SoC's timing | a build on three seeds; the figures to compare with are in [docs/results.md](docs/results.md#the-soc) |
| a figure in the documentation | the command that measures it, and the commits of Escapement and escapement-forth it was measured with (`sw/deps.mk`) |

The command for each check is at the top of the image's source in `sw/edf/`, and
[tools/README.md](tools/README.md) lists the checkers. A full run of the mutants
takes hours: say in the pull request which checks you ran.

A new mechanism in the unit should come with a check that fails without it, and a
mutant that the check catches.

## Conventions

- **Hazard3's files.** A change to a file under `hazard3/` is noted in the file's
  header, with the date and what changed, as the Apache licence asks and as the
  existing changes do. Files not changed stay as imported.
- **Off by default.** Each addition to the core is behind a parameter and off at
  reset, so that the core configured as the RP2350's runs existing software
  unchanged. `sim/rp2350/tb` is the check.
- **No cycle added.** Changes for the FPGA's clock have so far added no cycle to any
  path; a change that does should say so and give the figures.
- **The SoC follows the RP2350.** Peripherals keep the chip's addresses, registers
  and reset values, so that code for a Pico 2 runs unchanged. A difference is
  written down ([fpga/README.md](fpga/README.md#what-should-match)).
- **Style.** Follow the file you are in. Verilog as Hazard3's; C as Escapement's;
  each file starts with the copyright and licence line.
- **Documentation.** Reference pages describe the current state; dated notes go to
  [docs/history.md](docs/history.md). A figure names its command or its source.
  Terms are those of [docs/glossary.md](docs/glossary.md).

## Licence

The project is under the Apache License 2.0 ([LICENSE](LICENSE)). Its section 5
covers contributions: unless you state otherwise, what you submit is under the same
licence.
