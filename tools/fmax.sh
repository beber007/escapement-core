#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The core as sim/rp2350 configures it, placed and routed for an ECP5 (LFE5U-85F,
# speed grade 6, the 45F's too) through sim/fmax/fmax_top.v: its cells and its highest
# frequency, without Xh3edf, with it, with the windows of registers too, and
# with the deadline-monotonic priorities besides (docs/edf.md, "Cost").
#
#   OSS_CAD=~/opt/oss-cad-suite-20261212 tools/fmax.sh [SEED...]   # 1 by default
#
# VARIANTS names some of base, edf, edfw and edfwdm, all of them by default, and edfwmk,
# the (m,k)-firm tasks besides (docs/mk-firm.md).
#
# OSS_CAD is YosysHQ's OSS CAD Suite, for nextpnr-ecp5. The register file has no reset
# here, in each of them, so that it may lie in RAM.

set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SIM=$ROOT/sim/rp2350
BIN=${OSS_CAD:?set OSS_CAD to the OSS CAD Suite}/bin
WORK=${TMPDIR:-/tmp}/fmax.$$
[ $# -gt 0 ] || set -- 1

mkdir -p "$WORK"
sources=$(cd "$SIM" && HDL=$ROOT/hazard3/hdl "$ROOT/tools/listfiles" tb.f | tr "\n" " ")
for variant in ${VARIANTS:-base edf edfw edfwdm}; do
	# ESCAPEMENT_FPGA: the register file without a reset, so it can sit in RAM.
	case $variant in
	base) defs="-DESCAPEMENT_FPGA" ;;
	edf)  defs="-DESCAPEMENT_FPGA -DESCAPEMENT_EDF" ;;
	edfw) defs="-DESCAPEMENT_FPGA -DESCAPEMENT_EDF -DESCAPEMENT_WINDOWS" ;;
	edfwdm) defs="-DESCAPEMENT_FPGA -DESCAPEMENT_EDF -DESCAPEMENT_WINDOWS -DESCAPEMENT_DM" ;;
	edfwmk) defs="-DESCAPEMENT_FPGA -DESCAPEMENT_EDF -DESCAPEMENT_WINDOWS -DESCAPEMENT_DM -DESCAPEMENT_MK" ;;
	*) echo "fmax.sh: no variant $variant" >&2; exit 2 ;;
	esac
	"$BIN/yosys" -q -l "$WORK/$variant-yosys.log" -p "read_verilog $defs -I $SIM \
		-I $ROOT/hazard3/hdl $sources $ROOT/sim/fmax/fmax_top.v; \
		synth_ecp5 -top fmax_top -json $WORK/$variant.json" > /dev/null
	for seed in "$@"; do
		"$BIN/nextpnr-ecp5" --85k --package CABGA381 --speed 6 \
			--json "$WORK/$variant.json" --lpf-allow-unconstrained --freq 50 \
			--seed "$seed" --timing-allow-fail > "$WORK/$variant-$seed.log" 2>&1
		mhz=$(grep 'Max frequency for clock' "$WORK/$variant-$seed.log" | tail -1 |
			sed -E 's/.*: ([0-9.]+) MHz.*/\1/')
		cells=$(grep -E 'TRELLIS_COMB:|TRELLIS_FF:|DP16KD:' "$WORK/$variant-$seed.log" |
			head -3 | sed -E 's/^Info: +//; s/ +/ /g' | tr "\n" ";")
		echo "$variant seed $seed: $mhz MHz; $cells"
	done
done
rm -rf "$WORK"
