#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Faults put into Xh3edf and the windows of registers one at a time, each of which
# tools/check_edf.py must catch on CheckEDF and its variants, tools/check_overrun.py
# on CheckOverrun, tools/check_budget.py on CheckBudget (docs/edf.md, "Verification"),
# tools/check_umode.py on UmodeCheck and CheckUser (docs/umode.md), or, for the unit
# while the debugger halts the core, sim/unit/tb_edf_halt.v under Icarus Verilog, and
# for EDFCFG's bit that clears a slot's releases, sim/unit/tb_edf_clear.v:
#
#   tools/edf_mutants.sh [NAME...]     # all of them by default; some 10 min each
#
# Each mutant is a sed expression on one file of a copy of hazard3/hdl, built as
# sim/rp2350's tb-edf or tb-edfw is, then run. A mutant whose sed changes nothing is an
# error, so that a mutant never passes for want of applying.
#
# One fault is left out as equivalent: serving a result through the bypass to an
# instruction of another window (the window tests in hazard3_core.v's bypass). After a
# trap entry or an mret, a bubble passes M before the first instruction of the new
# window reaches X, which clears mw_rd, and M then holds only that window's; the run of
# CheckEDFW with the test removed for rs1 gave the trace of the core as it is, cycle for
# cycle (2026-12-13). The tests stay, as a guard that costs two comparators.

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SIM=$ROOT/sim/rp2350
SW=$ROOT/sw/edf
CXXRTL=$(yosys-config --datdir)/include/backends/cxxrtl/runtime
WORK=${TMPDIR:-/tmp}/edf-mutants.$$
CYCLES=${CYCLES:-13000000}
OSS_CAD=${OSS_CAD:-$HOME/opt/oss-cad-suite-20261212}

# name#file#sed expression (extended)#variant (edf or edfw)#image in sw/edf/build
MUTANTS='
latest#hazard3_edf.v#s/before\(absdl\[i\], best_dl_c\)/before(best_dl_c, absdl[i])/#edf#CheckEDF
tie#hazard3_edf.v#s/\(ties && best_dl == top_dl\)/(best_dl == top_dl)/#edf#CheckTiesStrict
strict#hazard3_edf.v#s/\(ties && best_dl == top_dl\)/(best_dl != best_dl)/#edf#CheckTies
deadline#hazard3_edf.v#s/absdl\[s\] <= arrival\[s\] \+ reldl\[s\];/absdl[s] <= arrival[s] + period[s];/#edf#CheckEDF
reclaim#hazard3_edf.v#s/ready\[best\] <= 1.b0;/ready[best] <= ready[best];/#edf#CheckEDF
nopush#hazard3_core.v#s/wp <= wp \+ 1.b1;/wp <= wp;/#edfw#CheckEDFW
nocount#hazard3_edf.v#s/overrun\[s\] <= 1.b1;/overrun[s] <= overrun[s];/#edf#CheckOverrun
noskip#hazard3_edf.v#s/arrival\[s\] \+ period\[s\];   \/\/ the release skipped/arrival[s];/#edf#CheckOverrun
nomtip#hazard3_csr.v#s/irq_timer \|\| edf_overrun;/irq_timer;/#edf#CheckOverrun
notbs#hazard3_edf.v#s/tbs_now = before\(tbs, now\) \? now : tbs;/tbs_now = now;/#edf#CheckTBS
nowait#hazard3_edf.v#s/dl_passed\[g\] = past\[g\] \|\| !before\(now, absdl\[g\]\);/dl_passed[g] = 1;/#edf#CheckTBS
nokeep#hazard3_edf.v#s/signal\[wrel\] <= 1.b1;/signal[wrel] <= signal[wrel];/#edf#CheckEDF
evstart#hazard3_edf.v#s/periodic\[top\] \? absdl\[top\] - reldl\[top\] : arrival\[top\];/absdl[top] - reldl[top];/#edfw#CheckTBSWL
nolevel#hazard3_edf.v#s/depth != 0 && trap_level == depth && started/depth != 0 \&\& started/#edf#CheckBudget
nostarted#hazard3_edf.v#s/trap_level == depth && started &&/trap_level == depth \&\&/#edfw#CheckBudgetWL
nospent#hazard3_edf.v#s/end else if \(!spent\[top\]\) begin/end else begin/#edf#CheckBudget
budget0#hazard3_edf.v#s/spent\[best\] <= budget\[best\] == \{WB\{1.b0\}\};/spent[best] <= 0;/#edf#CheckBudget
nobmtip#hazard3_edf.v#s/assign irq_overrun = \|overrun \|\| \|budget_ovr;/assign irq_overrun = |overrun;/#edf#CheckBudget
norestore#hazard3_edf.v#s/cur <= used\[below\];/cur <= cur;/#edf#CheckBudget
nokeep_pop#hazard3_csr.v#s/assign trap_pop = trapreg_update_exit && !mwindows_keep;/assign trap_pop = trapreg_update_exit;/#edfw#UmodeCheck
ecall_push#hazard3_csr.v#s/assign trap_push = trapreg_update_enter && except != EXCEPT_ECALL_U;/assign trap_push = trapreg_update_enter;/#edfw#UmodeCheck
keep_sticky#hazard3_csr.v#s/^			mwindows_keep <= 1.b0;/			mwindows_keep <= mwindows_keep;/#edfw#UmodeCheck
no_ovf#hazard3_csr.v#s/mwindows_ovf <= 1.b1;/mwindows_ovf <= mwindows_ovf;/#edfw#UmodeCheck
irq_pop#hazard3_csr.v#s/\.trapreg_update_exit  \(trap_pop\),/.trapreg_update_exit  (trapreg_update_exit),/#edfw#UmodeCheck
no_utime#hazard3_csr.v#s/decode_match = match_mrw \|\| edf_utime && match_uro;/decode_match = match_mrw;/#edfw#CheckUser
halt_tick#hazard3_edf.v#s/tick = enable && prescale == prescale_div && !halted;/tick = enable \&\& prescale == prescale_div;/#unit#tb_edf_halt
halt_prescale#hazard3_edf.v#s/end else if \(enable && !halted\) begin/end else if (enable) begin/#unit#tb_edf_halt
halt_charge#hazard3_edf.v#s/^( +)!halted;$/\11;/#unit#tb_edf_halt
clear_wait#hazard3_edf.v#s/ \& ~cleared;/;/#unit#tb_edf_clear
clear_pending#hazard3_edf.v#s/pending\[wsel\] <= 1.b0;/pending[wsel] <= pending[wsel];/#unit#tb_edf_clear
clear_signal#hazard3_edf.v#s/signal\[wsel\] <= 1.b0;/signal[wsel] <= signal[wsel];/#unit#tb_edf_clear
'

[ $# -gt 0 ] && WANT=" $* " || WANT=""
mkdir -p "$WORK"
make -C "$SW" -s build/CheckEDF.elf build/CheckEDFW.elf build/CheckTies.elf \
	build/CheckTiesStrict.elf build/CheckOverrun.elf build/CheckTBS.elf build/CheckTBSWL.elf \
	build/CheckBudget.elf build/CheckBudgetWL.elf build/UmodeCheck.elf build/CheckUser.elf \
	>/dev/null 2>&1 || {
	echo "edf_mutants.sh: sw/edf does not build" >&2; exit 2; }
echo "$MUTANTS" | while IFS='#' read -r name file expr variant image; do
	[ -z "$name" ] && continue
	case "$WANT" in ""|*" $name "*) ;; *) continue ;; esac
	dir=$WORK/$name
	rm -rf "$dir" && mkdir -p "$dir" && cp -R "$ROOT/hazard3/hdl" "$dir/hdl"
	sed -E "$expr" "$ROOT/hazard3/hdl/$file" > "$dir/hdl/$file"
	if cmp -s "$ROOT/hazard3/hdl/$file" "$dir/hdl/$file"; then
		echo "$name: the sed changed nothing in $file" >&2; echo "$name" >> "$WORK/missed"; continue
	fi
	if [ "$variant" = unit ]; then
		if "$OSS_CAD/bin/iverilog" -g2005 -I "$dir/hdl" -o "$dir/tb" "$ROOT/sim/unit/$image.v" \
			"$dir/hdl/hazard3_edf.v" > "$dir/build.txt" 2>&1 &&
			"$OSS_CAD/bin/vvp" -n "$dir/tb" > "$dir/run.txt" 2>&1 &&
			[ "$(tail -1 "$dir/run.txt")" = ok ]; then
			echo "$name: MISSED"; echo "$name" >> "$WORK/missed"
		else
			echo "$name: caught, $(head -1 "$dir/run.txt")"
		fi
		continue
	fi
	defs="-DESCAPEMENT_EDF"; elf=$SW/build/$image.elf
	[ "$variant" = edfw ] && defs="$defs -DESCAPEMENT_WINDOWS"
	sources=$(cd "$SIM" && HDL=$dir/hdl "$ROOT/tools/listfiles" tb.f | tr "\n" " ")
	yosys -q -l "$dir/yosys.log" -p "read_verilog $defs -I $SIM -I $dir/hdl $sources; \
		hierarchy -top tb; write_cxxrtl $dir/dut.cpp" >/dev/null 2>&1 &&
	c++ -O3 -std=c++17 -w -I "$CXXRTL" -I "$dir" "$SIM/tb.cpp" -o "$dir/tb" || {
		echo "$name: does not build:" >&2; tail -5 "$dir/yosys.log" >&2
		echo "$name" >> "$WORK/missed"; continue; }
	case "$image" in
	CheckOverrun*)
		check=check_overrun.py
		"$dir/tb" "$elf" --cycles 200000 --dump Starts 8 --dump Arrivals 8 \
			--symbol Instances --symbol Ends --symbol HookCalls --symbol HookArgument \
			--symbol HookTime --symbol Overruns --symbol TaskOverruns --symbol KeptArrival \
			--symbol Progress --symbol OtherRuns --symbol CheckStop > "$dir/run.txt" 2>&1 ;;
	CheckBudget*)
		check=check_budget.py
		"$dir/tb" "$elf" --cycles 1500000 --dump Used0 4 --dump Preempted0 4 \
			--dump Used1 40 --dump Elapsed1 40 --dump HookArgument 4 --dump HookRun 4 \
			--dump MaxCycles 4 --symbol HookCalls --symbol BudgetOverruns --symbol Overruns \
			--symbol Instances0 --symbol Instances1 --symbol CheckConfig > "$dir/run.txt" 2>&1 ;;
	UmodeCheck|CheckUser)
		check=check_umode.py
		"$dir/tb" "$elf" --cycles 1500000 --dump Results 11 > "$dir/run.txt" 2>&1 ;;
	*)
		check=check_edf.py
		"$dir/tb" "$elf" --cycles "$CYCLES" --dump CheckTasks 24 --dump TraceCount 1 \
			--dump Trace 8192 --symbol Overruns --symbol RegisterChecks \
			--symbol RegisterFault --symbol CheckConfig > "$dir/run.txt" 2>&1 ;;
	esac
	if python3 -I "$ROOT/tools/$check" < "$dir/run.txt" > "$dir/check.txt" 2>&1; then
		echo "$name: MISSED"; echo "$name" >> "$WORK/missed"
	else
		echo "$name: caught, $(grep -m1 -E 'error|no event|check_' "$dir/check.txt")"
	fi
done
status=0; [ -s "$WORK/missed" ] && status=1
[ -n "${KEEP:-}" ] && echo "kept: $WORK" || rm -rf "$WORK"
exit $status
