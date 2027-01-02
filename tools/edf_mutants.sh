#!/bin/sh
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# Faults put into Xh3edf and the windows of registers one at a time, each of which
# tools/check_edf.py must catch on CheckEDF and its variants, tools/check_overrun.py
# on CheckOverrun, tools/check_budget.py on CheckBudget (docs/edf.md, "Verification"),
# tools/check_umode.py on UmodeCheck and CheckUser (docs/umode.md), or, for the unit
# while the debugger halts the core, sim/unit/tb_edf_halt.v under Icarus Verilog, and
# for EDFCFG's bit that clears a slot's releases, sim/unit/tb_edf_clear.v, and for the
# deadline-monotonic priorities, sim/unit/tb_edf_dm.v, and the (m,k)-firm slots,
# sim/unit/tb_edf_mk.v:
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
latest#hazard3_edf.v#s/before\(key_i, best_key_c\)/before(best_key_c, key_i)/#edf#CheckEDF
tie#hazard3_edf.v#s/\(equal_preempts && best_key == top_key\)/(best_key == top_key)/#edf#CheckTiesStrict
strict#hazard3_edf.v#s/\(equal_preempts && best_key == top_key\)/(best_key != best_key)/#edf#CheckTies
deadline#hazard3_edf.v#s/absdl\[s\] <= arrival\[s\] \+ reldl\[s\];/absdl[s] <= arrival[s] + period[s];/#edf#CheckEDF
reclaim#hazard3_edf.v#s/ready\[best\] <= 1.b0;/ready[best] <= ready[best];/#edf#CheckEDF
nopush#hazard3_core.v#s/wp <= wp \+ 1.b1;/wp <= wp;/#edfw#CheckEDFW
nocount#hazard3_edf.v#s/overrun\[s\] <= 1.b1;/overrun[s] <= overrun[s];/#edf#CheckOverrun
noskip#hazard3_edf.v#s/arrival\[s\] \+ period\[s\];   \/\/ the release skipped/arrival[s];/#edf#CheckOverrun
nomtip#hazard3_csr.v#s/irq_timer \|\| edf_overrun;/irq_timer;/#edf#CheckOverrun
notbs#hazard3_edf.v#s/tbs_now = dm \|\| before\(tbs, now\) \? now : tbs;/tbs_now = now;/#edf#CheckTBS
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
dm_arrival#hazard3_edf.v#s/key\[s\] <= dm \? reldl\[s\] :/key[s] <=/#unit#tb_edf_dm
dm_event#hazard3_edf.v#s/rel_key = dm \? reldl\[rel_slot\] : rel_dl;/rel_key = rel_dl;/#unit#tb_edf_dm
dm_done#hazard3_edf.v#s/top_key <= \|EDF_DM \? key\[stack\[depth - 2.d2\]\] :/top_key <=/#unit#tb_edf_dm
dm_select#hazard3_edf.v#s/key_i = \|EDF_DM \? key\[i\] :/key_i =/#unit#tb_edf_dm
dm_lower#hazard3_edf.v#s/equal_preempts = dm \? best < top_slot :/equal_preempts = dm ? 0 :/#unit#tb_edf_dm
dm_higher#hazard3_edf.v#s/equal_preempts = dm \? best < top_slot :/equal_preempts = dm ? 1 :/#unit#tb_edf_dm
dm_top#hazard3_edf.v#s/top_slot <= top_next;/top_slot <= claim ? best : top_slot;/#unit#tb_edf_dm
dm_ties#hazard3_edf.v#s/equal_preempts = dm \? best < top_slot :/equal_preempts =/#unit#tb_edf_dm
dm_server#hazard3_edf.v#s/tbs_now = dm \|\| before/tbs_now = before/#unit#tb_edf_dm
dm_off#hazard3_edf.v#s/dm <= \|EDF_DM \&\& wdata\[3\];/dm <= wdata[3];/#unit#tb_edf_dm
mk_pattern#hazard3_edf.v#s/acc >= \{1.b0, mk_k\[s\]\};/acc > mk_k[s];/#unit#tb_edf_mk
mk_mod#hazard3_edf.v#s/acc = acc - \{1.b0, mk_k\[s\]\};/acc = 0;/#unit#tb_edf_mk
mk_overrun#hazard3_edf.v#s/mk_acc\[s\] <= acc\[7:0\];   \/\/ it counts/mk_acc[s] <= mk_acc[s];   \/\/ it counts/#unit#tb_edf_mk
mk_ready#hazard3_edf.v#s/ready\[s\] <= mandatory;/if (mandatory) ready[s] <= 1;/#unit#tb_edf_mk
mk_active#hazard3_edf.v#s/active\[s\] <= mandatory;/if (mandatory) active[s] <= 1;/#unit#tb_edf_mk
mk_replaced#hazard3_edf.v#s/waiting\[s\] <= !mandatory;/if (!mandatory) waiting[s] <= 1;/#unit#tb_edf_mk
mk_trial#hazard3_edf.v#s/if \(trial_next == s\)/if (0)/#unit#tb_edf_mk
mk_trial_next#hazard3_edf.v#s/if \(trial_next == s\)/if (trial_slot == s)/#unit#tb_edf_mk
mk_over_ready#hazard3_edf.v#s/opt_tried && ~\|ready;/opt_tried;/#unit#tb_edf_mk
mk_untried#hazard3_edf.v#s/opt_tried = trial && trial_slot == wrel &&/opt_tried =/#unit#tb_edf_mk
mk_slot#hazard3_edf.v#s/opt_tried = trial && trial_slot == wrel &&/opt_tried = trial \&\&/#unit#tb_edf_mk
mk_line_ready#hazard3_edf.v#s/admission <= \|waiting && ~\|ready && depth == 0;/admission <= |waiting \&\& depth == 0;/#unit#tb_edf_mk
mk_line_depth#hazard3_edf.v#s/admission <= \|waiting && ~\|ready && depth == 0;/admission <= |waiting \&\& ~|ready;/#unit#tb_edf_mk
mk_delete#hazard3_edf.v#s/waiting\[wsel\] <= 1.b0;/waiting[wsel] <= waiting[wsel];/#unit#tb_edf_mk
mk_enter#hazard3_edf.v#s/opt_write && wdata_raw\[6\]/0/#unit#tb_edf_mk
mk_leave#hazard3_edf.v#s/opt_write && wdata_raw\[7\]/0/#unit#tb_edf_mk
mk_cfg_trial#hazard3_edf.v#s/if \(trial_slot == wsel\)/if (0)/#unit#tb_edf_mk
mk_server#hazard3_edf.v#s/rdata = \|EDF_MK \? tbs :/rdata = |EDF_MK ? now :/#unit#tb_edf_mk
mk_range#hazard3_edf.v#s/opt_write && wrel < EDF_SLOTS/opt_write \&\& 1/#unit#tb_edf_mk
mk_raw#hazard3_edf.v#s/EDF_SLOTS \? wdata_raw\[5:4\]/EDF_SLOTS ? wdata[5:4]/#unit#tb_edf_mk
mk_off#hazard3_edf.v#s/\|EDF_MK/1'\''b1/g#unit#tb_edf_mk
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
	defs="-DESCAPEMENT_EDF -DESCAPEMENT_DM"; elf=$SW/build/$image.elf
	[ "$variant" = edfw ] && defs="$defs -DESCAPEMENT_MK -DESCAPEMENT_WINDOWS"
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
