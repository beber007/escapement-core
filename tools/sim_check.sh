#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The checks that need no board, but those docs/verification.md, "The layers", says are
# run by hand, from a clean tree, against the versions sw/deps.mk pins (STRICT=1): what
# the CI runs on each push to main or integration and on each pull request, unless it
# passed there on the same files (tools/ci_inputs.sh), and what a release asks before its
# tag.
#
#   tools/sim_check.sh [PART...] [--mutants]   # some 50 min on the Mac; with the
#                                              # mutants, hours more
#
# PART is one of those below, all of them by default; the CI runs each in a job of its
# own, and never one left out of the matrix of .github/workflows/sim.yml. Not two at
# once in one tree: they build into the same directories.
#
#   bench    the images on sim/rp2350's benches, and make -C fpga test: the unit alone
#            and the blocks of the SoC
#   soc      on soc_sim: the flash's boot, the pins, the masked sections, and
#            Escapement's kernel
#   memory   on soc_sim: the flash and the SDRAM from one core, the SDRAM from two
#   forth    on soc_sim: the Forth
#
# ESCAPEMENT and FORTH name the checkouts of Escapement and escapement-forth, as for
# make; they must be at the pinned commits. Each step's output goes to $LOG
# (sim-check.log by default); the script prints one line a step and stops at the
# first that fails, with the end of its output.

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOG=${LOG:-$ROOT/sim-check.log}
SIM=$ROOT/sim/rp2350
SW=$ROOT/sw/edf
PARTS=""; MUTANTS=""
for a in "$@"; do
	case "$a" in
	bench|soc|memory|forth) PARTS="$PARTS $a" ;;
	--mutants) MUTANTS=1 ;;
	*) echo "sim_check.sh: no part or option $a" >&2; exit 2 ;;
	esac
done
: > "$LOG"

step() {
	name=$1; shift
	echo "== $name" >> "$LOG"
	if "$@" >> "$LOG" 2>&1; then
		echo "$name: ok"
	else
		echo "$name: FAILED" >&2
		tail -20 "$LOG" >&2
		exit 1
	fi
}

# An image of sw/edf/build run on a bench of sim/rp2350, read by its checker, as
# tools/edf_mutants.sh runs them.
image() {
	check "$SIM/$1" "$SW/build/$2.elf" 13000000
}
# The same check over Escapement's kernel (sw/edf/target.h), on soc_sim, fewer cycles:
# 20,000 ticks, under half of the 42,000 after which CheckEDF's schedule repeats.
over_target() {
	check "$ROOT/fpga/build-sim/soc_sim" "$SW/build-checks/$1.elf" 3000000 --no-stop \
		${2:+--symbol $2}
}
check() {   # check SIMULATOR ELF CYCLES-OF-CheckEDF [OPTION...]
	bench=$1; elf=$2; cycles=$3; image=$(basename "$2" .elf); shift 3
	case "$image" in
	CheckOverrun*)
		"$bench" "$elf" "$@" --cycles 200000 --dump Starts 8 --dump Arrivals 8 \
			--symbol Instances --symbol Ends --symbol HookCalls --symbol HookArgument \
			--symbol HookTime --symbol Overruns --symbol TaskOverruns --symbol KeptArrival \
			--symbol Progress --symbol OtherRuns --symbol CheckStop |
			python3 -I "$ROOT/tools/check_overrun.py" ;;
	CheckBudget*)
		"$bench" "$elf" "$@" --cycles 1500000 --dump Used0 4 --dump Preempted0 4 \
			--dump Used1 40 --dump Elapsed1 40 --dump HookArgument 4 --dump HookRun 4 \
			--dump MaxCycles 4 --symbol HookCalls --symbol BudgetOverruns --symbol Overruns \
			--symbol Instances0 --symbol Instances1 --symbol CheckConfig |
			python3 -I "$ROOT/tools/check_budget.py" ;;
	CheckMargin)
		"$bench" "$elf" "$@" --cycles 900000 --symbol Optional --symbol Admitted \
			--symbol Late --symbol Longest | python3 -I "$ROOT/tools/check_margin.py" ;;
	UmodeCheck|CheckUser)
		"$bench" "$elf" "$@" --cycles 1500000 --dump Results 11 |
			python3 -I "$ROOT/tools/check_umode.py" ;;
	CheckMK*)
		"$bench" "$elf" "$@" --cycles "$cycles" --dump CheckTasks 24 --dump TraceCount 1 \
			--dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
			--symbol RegisterFault --symbol CheckConfig --dump CheckFirm 24 \
			--dump LeastCycles 8 --symbol CheckShare |
			python3 -I "$ROOT/tools/check_edf.py" ;;
	*)
		"$bench" "$elf" "$@" --cycles "$cycles" --dump CheckTasks 24 --dump TraceCount 1 \
			--dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
			--symbol RegisterFault --symbol CheckConfig |
			python3 -I "$ROOT/tools/check_edf.py" ;;
	esac
}

# The images of the SoC's memories and pins on soc_sim, each with its own criteria.
SOC=$ROOT/fpga/build-sim/soc_sim
FPGA=$SW/build-fpga
results() {   # the Results that soc_sim dumped, as words: dump NAME INDEX VALUE
	awk '$1 == "dump" && $2 == "Results" { printf "%s ", $4 }'
}
soc() {
	out=$("$SOC" "$FPGA/$1.elf" --cycles 40000000 2>&1) || return 1
	echo "$out"
	echo "$out" | grep -q "^done" && ! echo "$out" | grep -qi "error\|fail"
}
boot() {
	image=$(mktemp)
	python3 -I "$ROOT/tools/mkflash.py" "$FPGA/LatencyEDFW.elf" "$image" &&
	r=$("$SOC" "$FPGA/LatencyEDFW.elf" --instances 30 --flash "$image" | tee /dev/stderr)
	ok=$?; rm -f "$image"; [ $ok = 0 ] || return 1
	# docs/results.md's 23 cycles are GCC 16's: another compiler's code takes others.
	case $("${RV:-riscv64-elf-}gcc" -dumpversion) in
	16.*) echo "$r" | grep -q "Count 30, .*Min 23, Max 23" ;;
	*) echo "$r" | grep -q "Count 30," ;;
	esac
}
dual() {
	r=$("$SOC" "$FPGA/MemDual.elf" --cycles 6000000 --set Duration 40 --set Words 1024 \
		--dump Results 7 | results)
	echo "MemDual: $r"
	set -- $r
	[ "$1" = 0x4d445541 ] && [ "$3" = 0x00000000 ] && [ "$6" = 0x00000000 ] &&
		[ "$4" != 0x00000000 ] && [ "$7" != 0x00000000 ]
}
masking() {
	"$SOC" "$FPGA/MaskCheck.elf" --cycles 70000 --masking --dump Results 7 |
		python3 -I "$ROOT/tools/check_masking.py"
}
pins() {
	r=$("$SOC" "$FPGA/GpioCheck.elf" --cycles 700000 --set GpioWait 20 \
		--pins-at 200000 0x400 --pins-at 300000 0 --dump Results 4 | results)
	echo "GpioCheck: $r"; [ "$r" = "0x4750494f 0x0000000f 0x00000000 0x00000002 " ] || return 1
	r=$("$SOC" "$FPGA/PwmCheck.elf" --cycles 600000 --dump Results 7 | results)
	echo "PwmCheck: $r"; [ "$(echo $r | cut -d' ' -f1,3)" = "0x50574d20 0x00000000" ] || return 1
	r=$("$SOC" "$FPGA/SpiCheck.elf" --cycles 300000 --dump Results 6 --spi-loop | results)
	echo "SpiCheck: $r"; [ "$(echo $r | cut -d' ' -f1,3)" = "0x53504930 0x00000000" ] || return 1
	for i in DeviceTask DeviceTaskW; do
		r=$("$SOC" "$FPGA/$i.elf" --cycles 400000 --dump Results 6 | results)
		echo "$i: $r"
		[ "$(echo $r | cut -d' ' -f1-4)" = "0x44455654 0x00000014 0x00000014 0x00000000" ] ||
			return 1
	done
}

# LatencyPico2 on Escapement's target: 68 to 69 cycles with GCC 16, and under 100, the
# bound of docs/step9.md, with any.
target() {
	r=$("$SOC" "$SW/build-port-xh3edf/LatencyPico2.elf" --instances 15); ok=$?
	echo "$r"; [ $ok = 0 ] || return 1
	echo "$r" | sed -n 's/^Results: Count 15, .*Max \([0-9]*\),.*/\1/p' |
		{ read -r max && [ "$max" -lt 100 ]; }
}

# What several parts need, built once.
IMAGES=""; SIMULATOR=""
images() {
	[ -n "$IMAGES" ] || step "sw/edf, STRICT=1" make -C "$SW" -B STRICT=1 all fpga
	IMAGES=1
}
simulator() {
	[ -n "$SIMULATOR" ] || step "soc_sim" make -C "$ROOT/fpga" sim
	SIMULATOR=1
}

part_bench() {
	images
	step "fpga's unit benches" make -C "$ROOT/fpga" test
	step "Escapement's model of the unit" sh "$ROOT/tools/xh3edf_replay.sh" \
		"${ESCAPEMENT:-$HOME/projects/escapement}/test/host/xh3edf"
	step "this core's script of the unit" sh "$ROOT/tools/xh3edf_replay.sh" \
		"$ROOT/sim/unit/xh3edf"
	step "sim/rp2350's benches" make -C "$SIM"
	for i in CheckEDF CheckTies CheckTiesStrict CheckTBS CheckDM CheckDML CheckOverrun CheckBudget; do
		step "$i on tb-edf" image tb-edf $i
	done
	for i in CheckEDFW CheckTBSWL CheckDMW CheckDMWL CheckBudgetWL UmodeCheck CheckUser CheckMargin; do
		step "$i on tb-edfw" image tb-edfw $i
	done
	for i in CheckMK CheckMKW CheckMKDMW CheckMKQuiet; do
		step "$i on tb-edfw" check "$SIM/tb-edfw" "$SW/build/$i.elf" 4000000
	done
	for i in CheckMKFull CheckMKLater CheckMKOrder; do
		step "$i on tb-edfw" check "$SIM/tb-edfw" "$SW/build/$i.elf" 1500000
	done
}
part_soc() {
	images
	simulator
	step "booting from the flash on soc_sim" boot
	step "the pins on soc_sim" pins
	step "soc_sim --masking on known sections" masking
	step "CheckDMW on soc_sim" check "$SOC" "$FPGA/CheckDMW.elf" 3000000
	step "CheckMKW on soc_sim" check "$SOC" "$FPGA/CheckMKW.elf" 4000000
	step "Escapement's target, STRICT=1" make -C "$SW" -B STRICT=1 target
	step "Escapement's target on soc_sim" target
	step "the checks over Escapement's kernel, STRICT=1" make -C "$SW" -B STRICT=1 checks
	for i in CheckOverrun CheckOverrunStopW; do
		step "$i over Escapement's kernel" over_target $i
	done
	for i in CheckEDF CheckEDFW CheckTBSW CheckTies; do
		step "$i over Escapement's kernel" over_target $i LateReleases
	done
}
part_memory() {
	images
	simulator
	step "the flash and the SDRAM on soc_sim" soc MemCheck
	step "both cores on the SDRAM, on soc_sim" dual
}
part_forth() {
	step "sw/forth, STRICT=1" make -C "$ROOT/sw/forth" -B STRICT=1
	simulator
	step "the Forth on soc_sim" python3 -I "$ROOT/tools/check_forth.py"
	step "the Forth's trace on soc_sim" python3 -I "$ROOT/tools/check_forth.py" --trace
	step "the Forth with a page over Bluetooth" python3 -I "$ROOT/tools/check_forth.py" --linked
	step "the Forth with events" make -C "$ROOT/sw/forth" -B STRICT=1 machine \
		MEXTRA=-DFORTH_EVENTS MBUILD=build-e
	step "the Forth's events on soc_sim" python3 -I "$ROOT/tools/check_forth.py" --events \
		"$SOC" "$ROOT/sw/forth/build-e/forth.elf"
}

for p in ${PARTS:-bench soc memory forth}; do "part_$p"; done
[ -n "$MUTANTS" ] && step "the mutants" sh "$ROOT/tools/edf_mutants.sh"
echo "all ok"
