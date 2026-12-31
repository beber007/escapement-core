#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Escapement's scripts of CSR accesses for the EDF unit, test/host/xh3edf/*.txt there,
# replayed on hazard3/hdl/hazard3_edf.v under Icarus Verilog (sim/unit/tb_edf_script.v):
# each read must give the value Escapement's host model gives. A script that passes here
# and on the host ties the model to the unit. The unit is built without its
# deadline-monotonic priorities (EDF_DM), then with them; a script whose name begins by dm
# asks for them, and runs on the second alone.
#
#   tools/xh3edf_replay.sh [DIR] [SETTLE]
#
# DIR holds the scripts, $ESCAPEMENT/test/host/xh3edf by default; SETTLE, the cycles the
# unit is left after each step, 600 by default. Prints a line a script and a build, and fails on the
# first that differs, with its differences.

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR=${1:-${ESCAPEMENT:-}/test/host/xh3edf}
SETTLE=${2:-600}
OSS_CAD=${OSS_CAD:-$HOME/opt/oss-cad-suite-20261212}
WORK=${TMPDIR:-/tmp}/xh3edf-replay.$$
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK"

set -- "$DIR"/*.txt
if [ ! -f "$1" ]; then
	echo "xh3edf_replay.sh: no script in $DIR" >&2
	exit 1
fi
for dm in 0 1; do
	"$OSS_CAD/bin/iverilog" -g2005 -I "$ROOT/hazard3/hdl" -P "tb_edf_script.EDF_DM=$dm" \
		-o "$WORK/tb" "$ROOT/sim/unit/tb_edf_script.v" \
		"$ROOT/hazard3/hdl/hazard3_edf.v" || exit 1
	for script in "$@"; do
		name=$(basename "$script" .txt)
		case "$dm$name" in 0dm*) continue ;; esac
		python3 -I "$ROOT/tools/xh3edf_steps.py" "$script" "$WORK/$name.hex" || exit 1
		"$OSS_CAD/bin/vvp" -n "$WORK/tb" +steps="$WORK/$name.hex" +settle="$SETTLE" \
			> "$WORK/$name.log" 2>&1
		if [ "$(tail -1 "$WORK/$name.log")" = ok ]; then
			echo "$name, EDF_DM $dm: ok, $(tail -2 "$WORK/$name.log" | head -1)"
		else
			echo "$name, EDF_DM $dm: FAILED" >&2
			grep -v '^FATAL: \|^ *Time: .* Scope: \|Not enough words' "$WORK/$name.log" >&2
			exit 1
		fi
	done
done
