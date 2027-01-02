# Review instructions

The reviews of this repository follow the plugin
[`review-method`](https://github.com/beber007/review-method), at the commit that
`.claude/settings.json` pins. `CLAUDE.md` brings this file in, so that `/code-review`
reads it. The first four sections are for each review. The others are for the plugin.

## What Important means here

Important means a wrong behaviour, or a false statement. Here, that is above all:

- The unit, or a peripheral, loses an event that comes in the cycle of a write to its
  register (f8cbd3c, 24967e4).
- Tasks run in an order that is not EDF's, or a release is lost, or runs after its slot
  was deleted (f8cbd3c, b8e25fb, 532fba3).
- A number out of range reaches a real slot through its low bits (b8e25fb).
- A write changes what the RP2350 holds fixed (fb202a8).
- One core does not see the other's write, through a mirror for instance (6cc68d5).
- A peripheral of the SoC answers a driver otherwise than the RP2350's, and no text says
  so (7e9fe8b).
- The simulation passes and the board fails: the models share the design's mistake
  (c187de2), or cannot drive an input, as a debugger's halt (e359a70).
- A constant holds at one clock only: the clock is set in `fpga/clock.mk` (ee8b02a).
- A check passes what it is there to catch: a trace cut short (#11), a mutant that
  changes nothing (47378ac), a mutant the CI never runs (0aa9d70).
- A text lies: the RTL contradicts it (#4), or an estimate is given as a result
  (a40e2c4).

Style, naming and rewording are Nit at most.

## Cap the nits

Report at most five Nits per review, except for a change of documentation alone:
there, report every one, since its plain style is part of what it is reviewed for.

## Do not report

- Under `hazard3/`, the files this project has not changed: they are Hazard3's, as
  imported at 85612c1.
- `fpga/rom.vh`: `make -C fpga rom` makes it from `fpga/rom.S`. Do report a change to
  one of the two without the other.

## Always check

- Each fault fixed: a check seen to fail on it first or, where no simulation reaches it,
  the reason written in the commit.
- Each new mechanism of the unit: a check that fails without it, and a mutant in
  `tools/edf_mutants.sh`, named in the matrix of `.github/workflows/sim.yml` too.
- Each expression changed in `hazard3/hdl`: does a mutant's `sed` still match it?
- Each change to a file of Hazard3: is it noted in the file's header, with its date?
- Each addition to the core: is it behind a parameter, and off at reset?
- Each path changed in the core: does it add a cycle? If so, a text gives the figures.
- Each figure in a text: is there the command, or the measurement with its date, its
  board or simulator, and the commits it was built from?

## How deep, by risk

- **Standard**, one run: a change of nothing but these, with or without Markdown or the
  pictures of `docs/images`: the images that check or measure (in `sw/edf`, each `.c`
  and `.S` but `edf.c` and `edf_a.S`), the benches (`sim/unit/`, `fpga/test/`,
  `sim/rp2350/` but `config_rp2350.vh`), the simulator (`fpga/soc_sim.cpp`), the tools
  but `listfiles` and `rom_vh.py`, and the CI.
- **Deep**, three runs: anything else, above all what goes into the core, the kernel,
  the Forth's platform or the bitstream. `sim/rp2350/config_rp2350.vh`, the parameters
  of both cores, and the pins of `sw/deps.mk` do.
- **Documentation alone**, a change of nothing but Markdown files and the pictures of
  `docs/images`: one run, then one run on its fixes.

## Commands a review may run

- `"Bash(make -C fpga test)"`: the benches of the SoC's blocks, and four of the EDF
  unit, `tb_edf_halt`, `tb_edf_clear`, `tb_edf_dm` and `tb_edf_mk`. 39 s on the Mac on
  2026-12-31, before the last of them.
- `"Bash(make -C sw/edf all)"`: build the images that check the kernel and the unit.

No rule allows `make` as a whole: `make -C fpga prog` loads a bitstream into the board.
A review runs no tool that reaches a board, such as `tools/fpga_run.py`.

## Checks before the reviews

- `git fetch origin`, so that `origin/integration` is the `integration` of now.
- `make -C fpga test`.
- The checks that the table of `CONTRIBUTING.md` gives for what changed. For the Deep
  tier, `tools/sim_check.sh` runs many of them, in some 50 minutes, but not all: it
  builds `CheckEDFWL` and `PmpCheck`, for instance, and does not run them. Compare its
  steps with the table, and run the others by hand. It needs
  `ESCAPEMENT` and `FORTH` to name checkouts at the commits of `sw/deps.mk`, and `LOG` a
  file outside the repository.
- For a change to the unit or the windows, `tools/edf_mutants.sh`, all the mutants, some
  9 hours: a rename can leave one that changes nothing, which the script reports. The CI
  runs them on Mondays or by hand, not on a pull request:
  `gh workflow run sim.yml --ref BRANCH -f mutants=true` runs them side by side, once
  the branch is pushed, with the other jobs again.

Before a merge, the CI passes too: it runs `tools/sim_check.sh`, a job for each part,
and builds the bitstream, which fails if the SoC misses its clock. It skips a job that
already passed on the same files.

## Other reviewers

- `mistral`: `python3 ~/atelier/outils/relire.py --commits RANGE`. It is on the
  maintainer's machines only: elsewhere, go on without it.

## The end of the reviews

With a merge.
