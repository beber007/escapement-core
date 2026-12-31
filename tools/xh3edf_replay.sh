#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Escapement's scripts of CSR accesses for the EDF unit, test/host/xh3edf/*.txt there,
# replayed on hazard3/hdl/hazard3_edf.v under Icarus Verilog (sim/unit/tb_edf_script.v):
# each read must give the value Escapement's host model gives. A script that passes here
# and on the host ties the model to the unit.
#
#   tools/xh3edf_replay.sh [DIR] [SETTLE]
#
# DIR holds the scripts, $ESCAPEMENT/test/host/xh3edf by default; SETTLE, the cycles the
# unit is left after each step, 600 by default. Prints a line a script, and fails on the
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
"$OSS_CAD/bin/iverilog" -g2005 -I "$ROOT/hazard3/hdl" -o "$WORK/tb" \
	"$ROOT/sim/unit/tb_edf_script.v" "$ROOT/hazard3/hdl/hazard3_edf.v" || exit 1
for script in "$@"; do
	name=$(basename "$script" .txt)
	python3 -I "$ROOT/tools/xh3edf_steps.py" "$script" "$WORK/$name.hex" || exit 1
	"$OSS_CAD/bin/vvp" -n "$WORK/tb" +steps="$WORK/$name.hex" +settle="$SETTLE" \
		> "$WORK/$name.log" 2>&1
	if [ "$(tail -1 "$WORK/$name.log")" = ok ]; then
		echo "$name: ok, $(tail -2 "$WORK/$name.log" | head -1)"
	else
		echo "$name: FAILED" >&2
		grep -v '^FATAL: \|^ *Time: .* Scope: \|Not enough words' "$WORK/$name.log" >&2
		exit 1
	fi
done
