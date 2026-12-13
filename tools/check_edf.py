#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check a schedule that Xh3edf ran against earliest deadline first.

    sim/rp2350/tb-edf sw/edf/build/CheckEDF.elf --cycles N --dump CheckTasks 24 \\
        --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \\
        --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py

Reads the tasks' timing (CheckTasks: period, relative deadline, execution, in ticks) and
the trace of their starts, ends and releases (sw/edf/CheckEDF.c), then replays it tick
by tick against EDF and checks:

- each start is of an instance released and not yet started, whose deadline is the
  earliest of all such instances released by its claim, CLAIM cycles before its log at
  the latest, and strictly earlier than that of the task it preempts (or equal to it
  with EDF_TIES_PREEMPT);
- each end is of the task on top, and within its deadline;
- an instance that should run, its deadline the earliest of those released, and
  strictly earlier than the running task's (or equal with EDF_TIES_PREEMPT), or
  none running, starts within LATENCY_CYCLES of the instant it became due (its
  arrival's tick, or the end that left it first), and within LATENCY ticks at worst; an
  instance that stops being due, an earlier one released, is timed afresh when it is
  due again;
- every periodic instance whose deadline has passed has ended, and no overrun;
- the idle loop ran and found the registers it set unchanged, after every preemption.

The edge of each tick is placed at the latest the logged cycles allow, so that a release
is placed no earlier than it was, and a delay no longer. CheckConfig gives EDF_LEAD,
the ticks by which a periodic instance is released before its arrival, and bit 8 for
EDF_TIES_PREEMPT: an instance released early is selected from its release, but starts
at its arrival, from which its delay counts.
"""

import sys

LATENCY = 2          # ticks from when an instance should run to its start
LATENCY_CYCLES = 120 # cycles from when an instance should run to its logged start
TICK = 150           # cycles a tick, EDF_TICK_CYCLES in sw/edf/edf.h
RELEASE = 2          # cycles from a tick's edge to a release the unit can select
CLAIM = 25           # cycles a start is logged after its claim, at the least
START, END, PEND = 0, 1, 2
FIRST_ARRIVAL = 20   # EDF_START_LEAD in sw/edf/edf.h


def parse(lines):
    dumps, symbols = {}, {}
    for line in lines:
        parts = line.split()
        if len(parts) == 4 and parts[0] == "dump":
            dumps.setdefault(parts[1], []).append(int(parts[3], 16))
        elif len(parts) == 2 and parts[0].endswith(":") and parts[1].isdigit():
            symbols[parts[0][:-1]] = int(parts[1])
    return dumps, symbols


def before(a, b):
    return ((a - b) & 0xffffffff) >= 0x80000000


def main():
    dumps, symbols = parse(sys.stdin)
    for name in ("CheckTasks", "TraceCount", "Trace"):
        if name not in dumps:
            sys.exit(f"check_edf.py: no dump of {name} on the input")
    config = symbols.get("CheckConfig", 0)
    lead, ties = config & 0xff, bool(config >> 8 & 1)

    def preempts(dl, top_dl):
        return before(dl, top_dl) or (ties and dl == top_dl)

    raw = dumps["CheckTasks"]
    tasks = [tuple(raw[3 * i:3 * i + 3]) for i in range(len(raw) // 3)]
    tasks = [t for t in tasks if t[1]]
    count = dumps["TraceCount"][0]
    trace = dumps["Trace"]
    if count >= len(trace) // 2:
        print(f"note: the trace is full, {count} events")
        count = len(trace) // 2
    events = []
    for n in range(count):
        word = trace[2 * n + 1]
        events.append((word & 0x3ffffff, word >> 30, word >> 26 & 0xf, trace[2 * n]))
    if not events:
        sys.exit("check_edf.py: no event in the trace")
    errors = []
    # The cycle of the tick 0's edge, at the latest the events allow; the edge of tick t
    # is then base + TICK * t at the latest, which makes a delay the shortest it can be.
    base = min(cycle - TICK * t for t, _, _, cycle in events)

    def error(text):
        if len(errors) < 30:
            errors.append(text)

    # Instances: slot -> list of [arrival, deadline, start, end, release].
    instances = {s: [] for s in range(len(tasks))}
    last_tick = events[-1][0]
    for s, (period, dl, _) in enumerate(tasks):
        if period:
            a = FIRST_ARRIVAL
            while a <= last_tick:
                instances[s].append([a, a + dl, None, None, a - lead])
                a += period
    stack = []             # instances running, the top last
    longest = [0]          # the longest delay from due to start, in cycles
    should_since = {}      # id(instance) -> (tick, slot, instance, cycle) it became due

    def released(t, strict, by=None):
        # Instances released and not started at tick t: those of earlier ticks, and with
        # strict false those of tick t too, or, given a cycle, those of tick t released
        # by it at the latest.
        out = []
        for s, insts in instances.items():
            for inst in insts:
                if inst[2] is not None:
                    continue
                if inst[4] < t or (inst[4] == t and (
                        not strict if by is None else base + TICK * t + RELEASE <= by)):
                    out.append((s, inst))
        return out

    def mark_due(t, cycle):
        # The ready instances of the earliest deadline are due, when they preempt the
        # running task; an instance due before and no longer is timed afresh. One
        # released early is due from its arrival at the soonest.
        top_dl = stack[-1][1][1] if stack else None
        ready = released(t, strict=False)
        now = set()
        if ready:
            first = ready[0][1][1]
            for _, inst in ready:
                if before(inst[1], first):
                    first = inst[1]
            if top_dl is None or preempts(first, top_dl):
                for s, inst in ready:
                    if inst[1] == first:
                        now.add(id(inst))
                        since = max(t, inst[0])
                        should_since.setdefault(
                            id(inst), (since, s, inst,
                                       max(cycle, base + TICK * inst[0])))
        for key, (_, _, inst, _) in list(should_since.items()):
            if key not in now and inst[2] is None:
                del should_since[key]

    def check_due(t):
        mark_due(t, base + TICK * t)
        for key, (since, s, inst, _) in list(should_since.items()):
            if inst[2] is not None:
                del should_since[key]
            elif since <= t and t - since > LATENCY:
                error(f"tick {t}: slot {s}, released at {inst[0]}, deadline {inst[1]}, "
                      f"due since {since}, has not started")
                del should_since[key]

    prev_t = events[0][0]
    for t, kind, slot, cycle in events:
        for tick in range(prev_t, t):
            check_due(tick)
        prev_t = max(prev_t, t)
        # Arrivals of this tick already released, and due if they come first.
        if cycle >= base + TICK * t + RELEASE:
            mark_due(t, base + TICK * t)
        if kind == PEND:
            # A release of an event-driven task, lost while an instance of it is active.
            if all(i[3] is not None for i in instances[slot]):
                instances[slot].append([t, t + tasks[slot][1], None, None, t])
            continue
        if kind == START:
            if True:
                cands = [i for i in instances[slot] if i[2] is None and i[0] <= t]
                if not cands:
                    error(f"tick {t}: slot {slot} starts with no instance released")
                    continue
                inst = cands[0]
                if len(cands) > 1:
                    error(f"tick {t}: slot {slot} has {len(cands)} instances released")
            for s, other in released(t, strict=True, by=cycle - CLAIM):
                if other is not inst and before(other[1], inst[1]):
                    error(f"tick {t}: slot {slot} (deadline {inst[1]}) starts while slot "
                          f"{s} (deadline {other[1]}) waits")
            if stack and not preempts(inst[1], stack[-1][1][1]):
                error(f"tick {t}: slot {slot} (deadline {inst[1]}) preempts slot "
                      f"{stack[-1][0]} (deadline {stack[-1][1][1]})")
            due = should_since.get(id(inst))
            if due is not None:
                longest[0] = max(longest[0], cycle - due[3])
            if due is not None and cycle - due[3] > LATENCY_CYCLES:
                error(f"tick {t}: slot {slot} starts {cycle - due[3]} cycles after it became "
                      f"due, at tick {due[0]}")
            inst[2] = t
            stack.append((slot, inst))
        elif kind == END:
            if not stack or stack[-1][0] != slot:
                error(f"tick {t}: slot {slot} ends but {stack[-1][0] if stack else 'none'} "
                      "is on top")
                continue
            _, inst = stack.pop()
            inst[3] = t
            if t > inst[1]:
                error(f"tick {t}: slot {slot} ends past its deadline {inst[1]}")
            mark_due(t, cycle)

    for s, insts in instances.items():
        for inst in insts:
            if inst[1] < last_tick - LATENCY and inst[3] is None:
                error(f"slot {s}: instance released at {inst[0]}, deadline {inst[1]}, "
                      "never ended")
    if symbols.get("Overruns", 0):
        error(f"overruns: 0x{symbols['Overruns']:x}")
    if symbols.get("RegisterFault", 0):
        error(f"the idle loop found register {symbols['RegisterFault']} of its list changed")
    if "RegisterChecks" in symbols and symbols["RegisterChecks"] == 0:
        error("the idle loop never checked its registers")

    starts = sum(1 for e in events if e[1] == START)
    print(f"{len(events)} events over ticks {events[0][0]} to {last_tick}, {starts} starts, "
          f"{len(tasks)} tasks; the longest start after due, {longest[0]} cycles")
    if errors:
        for e in errors:
            print("error:", e)
        sys.exit(1)
    print("ok: every start, preemption, end and deadline as EDF orders them"
          + (f", released {lead} ticks early" if lead else "")
          + (", ties preempt, as in Escapement 0.2" if ties else ", ties strict"))


if __name__ == "__main__":
    main()
