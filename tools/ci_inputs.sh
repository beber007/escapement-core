#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The files that a long job of .github/workflows/sim.yml reads, so that the CI does not
# run it again on files with which it already passed:
#
#   tools/ci_inputs.sh JOB            # their list: JOB is bitstream or checks
#   tools/ci_inputs.sh JOB --key      # a hash of their paths, modes and contents
#   tools/ci_inputs.sh JOB --prune    # delete every other tracked file (CI only)
#
# The CI prunes before it runs the job: a file missing here then fails the job, instead
# of letting it be skipped after a change to that file. All of it is read from git's
# index, so a change counts once added.

set -eu
cd "$(dirname "$0")/.."
export LC_ALL=C

inputs() {   # git ls-files's options, then the job
	case "$2" in
	bitstream)
		git ls-files $1 -- fpga hazard3/hdl sim/rp2350/config_rp2350.vh tools/listfiles \
			tools/ci_inputs.sh .github/workflows/sim.yml .github/actions/deps \
			':!*.md' ':!fpga/test' ':!fpga/soc_sim.cpp' ;;
	checks)
		git ls-files $1 -- . ':!*.md' ':!docs/images' ;;
	*)
		echo "ci_inputs.sh: no job $2" >&2; exit 2 ;;
	esac
}

job=${1:-}
case "${2:-}" in
"")
	inputs "" "$job" ;;
--key)
	list=$(inputs -s "$job")
	printf '%s\n' "$list" | git hash-object --stdin ;;
--prune)
	[ "${CI:-}" = true ] || { echo "ci_inputs.sh: --prune is for the CI" >&2; exit 2; }
	list=$(inputs "" "$job")   # apart: a pipe would hide a failure, and delete all
	keep=$(mktemp); all=$(mktemp)
	printf '%s\n' "$list" | sort > "$keep"
	git ls-files | sort > "$all"
	# Without -f: a name git quotes, which rm does not find, fails here.
	comm -13 "$keep" "$all" | while IFS= read -r f; do rm -- "$f" < /dev/null || exit 1; done
	rm -f "$keep" "$all" ;;
*)
	echo "ci_inputs.sh: no option $2" >&2; exit 2 ;;
esac
