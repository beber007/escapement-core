#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check the budgets of Xh3edf from what sw/edf/CheckBudget.c leaves, as
sim/rp2350's tb, fpga/build-sim/soc_sim or tools/fpga_run.py print it (CheckBudget.c
gives the command).

- Task 0's count is the same at each instance within SPREAD cycles, and REFILL more
  for each preemption more, though it is preempted a different number of times: the
  preemptions are not counted, only the few cycles the core takes to fetch again after
  the mret back into the task, which count for it. A preemption itself costs hundreds.
- Task 1's count is the cycles from its first instruction to its last plus the
  handler's few, the same within SPREAD, and never more by EXTRA: neither the wait of
  an early release nor anything else is counted. --chained N allows N cycles more
  between two instances, for a kernel whose handler does less once a slot is claimed at
  the end of a task than once it is at an interrupt, as Escapement's, whose
  BudgetPico2 this checks too: 16 there, the registers it has pushed already, and
  none with the core's windows, which spare it that push.
- The budget hook is called three times, with the task's argument: task 3 once, past
  its 10 ticks, task 2 twice, past 100 then past 20, the budget it set during the
  instance before; and no overrun. The count the hook reads, OSGetTaskCycles, is past
  the budget by one cycle, where the unit sets the bit, and by the task's few until the
  core takes the interrupt: at most LATE in all. A threshold off by one cycle is not
  seen here.
- OSGetMaxCycles gives the longest count of each task, its last cycles added.
"""

import argparse
import re
import sys

SPREAD = 8   # cycles
REFILL = 4   # cycles a preemption
EXTRA = 60   # cycles: the handler's instructions around the task, a call and a return
LATE = 10    # cycles
HOOKS = [(3, 10), (2, 100), (2, 20)]   # (task, budget in ticks), in their order


def main():
    parser = argparse.ArgumentParser(description="Check the budgets of Xh3edf.")
    parser.add_argument("--chained", type=int, default=0, metavar="N",
                        help="cycles more allowed between task 1's instances")
    spread1 = SPREAD + parser.parse_args().chained
    sym, dump = {}, {}
    for line in sys.stdin:
        m = re.match(r"(\w+): (\d+)$", line.strip())
        if m:
            sym[m.group(1)] = int(m.group(2))
        m = re.match(r"dump (\w+) (\d+) (0x[0-9a-f]+)$", line.strip())
        if m:
            dump.setdefault(m.group(1), {})[int(m.group(2))] = int(m.group(3), 16)
    need_sym = ["HookCalls", "BudgetOverruns", "Overruns", "Instances0", "Instances1",
                "CheckConfig"]
    need_dump = {"Used0": 4, "Preempted0": 4, "Used1": 40, "Elapsed1": 40,
                 "HookArgument": 4, "HookRun": 4, "MaxCycles": 4}
    missing = [n for n in need_sym if n not in sym] + \
              [n for n, k in need_dump.items() if len(dump.get(n, {})) < k]
    if missing:
        sys.exit("check_budget.py: not in the input: " + ", ".join(missing))
    arr = {n: [dump[n][i] for i in range(k)] for n, k in need_dump.items()}
    tick = sym["CheckConfig"] >> 16
    lead = sym["CheckConfig"] & 0xff
    faults = []

    if sym["Instances0"] < 4 or sym["Instances1"] < 40:
        faults.append(f"too few instances: {sym['Instances0']} of task 0, "
                      f"{sym['Instances1']} of task 1")
    used0, pre0 = arr["Used0"], arr["Preempted0"]
    if max(used0) - min(used0) > SPREAD + REFILL * (max(pre0) - min(pre0)):
        faults.append(f"task 0 counted {min(used0)} to {max(used0)} cycles, preempted "
                      f"{pre0} times")
    if len(set(pre0)) < 2:
        faults.append(f"task 0 was preempted {pre0} times: the same each instance, "
                      "which checks nothing")
    diff1 = [u - e for u, e in zip(arr["Used1"], arr["Elapsed1"])]
    if min(diff1) < 0 or max(diff1) > EXTRA or max(diff1) - min(diff1) > spread1:
        faults.append(f"task 1's count less its own cycles was {min(diff1)} to "
                      f"{max(diff1)}, not 0 to {EXTRA} within {spread1}")

    calls = list(zip(arr["HookArgument"], arr["HookRun"]))[:sym["HookCalls"]]
    if [task for task, _ in calls] != [task for task, _ in HOOKS]:
        faults.append(f"the budget hook was called for tasks "
                      f"{[task for task, _ in calls]}, not {[task for task, _ in HOOKS]}")
    else:
        for (task, run), (_, ticks) in zip(calls, HOOKS):
            least = ticks * tick + 1
            if not least <= run <= least + LATE:
                faults.append(f"task {task}'s count in the hook was {run}, not "
                              f"{least} to {least + LATE}")
    if sym["BudgetOverruns"] != len(HOOKS):
        faults.append(f"OSGetBudgetOverruns gave {sym['BudgetOverruns']}, not {len(HOOKS)}")
    if sym["Overruns"] != 0:
        faults.append(f"{sym['Overruns']} overruns")

    longest = arr["MaxCycles"]
    for task, most in [(0, max(used0)), (1, max(arr["Used1"]))]:
        if not most <= longest[task] <= most + EXTRA:
            faults.append(f"OSGetMaxCycles({task}) gave {longest[task]}, its longest "
                          f"count read {most}")
    for task, ticks in [(2, 100), (3, 10)]:
        if longest[task] <= ticks * tick + 1:
            faults.append(f"OSGetMaxCycles({task}) gave {longest[task]}, not past its "
                          "budget")

    if faults:
        print("check_budget.py: FAIL: " + "; ".join(faults))
        sys.exit(1)
    print(f"check_budget.py: ok{', EDF_LEAD ' + str(lead) if lead else ''}: task 0 "
          f"{min(used0)} to {max(used0)} cycles, preempted {min(pre0)} to {max(pre0)} "
          f"times; task 1 its own cycles plus {min(diff1)} to {max(diff1)}; hooks "
          f"{calls}; longest {longest}")


if __name__ == "__main__":
    main()
