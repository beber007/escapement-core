#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check a schedule that Xh3edf ran against earliest deadline first, or, with
CheckConfig's bit 10, against deadline-monotonic priorities.

    sim/rp2350/tb-edf sw/edf/build/CheckEDF.elf --cycles N --dump CheckTasks 24 \\
        --dump TraceCount 1 --dump Trace 8192 --symbol Overruns --symbol RegisterChecks \\
        --symbol RegisterFault --symbol CheckConfig | tools/check_edf.py

Reads the tasks' timing (CheckTasks: period, relative deadline, execution, in ticks) and
the trace of their starts, ends and releases (sw/edf/CheckEDF.c), then replays it tick
by tick against EDF and checks:

- each start is of an instance released and not yet started, whose deadline is the
  earliest of all such instances released by its claim, CLAIM cycles before its log at
  the latest, and strictly earlier than that of the task it preempts (or equal to it
  unless EDF_TIES_STRICT);
- each start is of an instance whose deadline, as the unit gave it, is the one EDF and
  the total bandwidth server give it: an event-driven release counts its deadline
  from the later of its time and the server's last deadline, waits for the slot's
  last deadline if that is still ahead, and if the slot is active or waiting is kept
  for the end of its instance, once, a second one lost; the unit must find the slot
  active exactly when the model has an instance of it not ended;
- each end is of the task on top, and within its deadline;
- an instance that should run, its deadline the earliest of those released, and
  strictly earlier than the running task's (or equal unless EDF_TIES_STRICT), or
  none running, starts within LATENCY_CYCLES of the instant it became due (its
  arrival's tick, or the end that left it first; EVENT_END_CYCLES after some ends), and
  within LATENCY ticks at worst; an
  instance that stops being due, an earlier one released, is timed afresh when it is
  due again;
- every periodic instance whose deadline has passed has ended, and no overrun;
- all of this up to the end of the run, which the simulators' line "N cycles" gives,
  less START_CYCLES, unless the trace is full: a kernel that stops leaves instances due
  (#11);
- the idle loop ran and found the registers it set unchanged, after every preemption.

The edge of each tick is placed at the latest the logged cycles allow, so that a release
is placed no earlier than it was, and a delay no longer. CheckConfig gives EDF_LEAD,
the ticks by which a periodic instance is released before its arrival, and bit 8 when
ties preempt: an instance released early is selected from its release, but starts
at its arrival, from which its delay counts.

Under deadline-monotonic priorities, "earliest deadline" above reads as the shortest
relative deadline, the lowest slot among equals, which preempts too; and an event-driven
release counts its deadline from its own time, there being no server.

With a dump of CheckFirm, m, k and the declared execution of each slot, periodic slots are
(m,k)-firm (docs/mk-firm.md): instance i is mandatory when i mod k is floor(ceil(i m / k)
k / m), and those are checked as above. An optional one may start only when no other
instance is released, ADMIT cycles before its log at the latest, or runs, and if its
execution, the mandatory work released before its deadline and the event-driven tasks'
share end before it, by the model's own sum; it must then end by its deadline. One for
which that holds with FIRM_SLACK to spare when the processor first falls idle, and stays
so for FIRM_IDLE ticks, must start. LeastCycles, the fewest cycles the unit counted in an
instance of each slot, must be near its execution.
"""

import sys

LATENCY = 2          # ticks from when an instance should run to its start
LATENCY_CYCLES = 120 # cycles from when an instance should run to its logged start
EVENT_END_CYCLES = 300 # the same after the end of an event-driven task over Escapement's
                       # kernel, which queues it on its event first: 263 at most measured
                       # (2027-01-02, tb-edfmk and ULX3S)
FIRM_CYCLES = 150    # the same over that kernel with (m,k)-firm tasks: an instance may come
                     # as an admission test ends, or as the start of the one admitted is
                     # logged, interrupts off: 131 at most in the trace (2027-01-02, ULX3S)
FIRM_END_CYCLES = 150  # the same after the end of a periodic task over that kernel with
                       # its (m,k)-firm tasks, which counts the instance first: 144 at
                       # most measured (2027-01-02, tb-edfmk)
TICK = 150           # cycles a tick, EDF_TICK_CYCLES, unless the image's CheckConfig gives it
START_CYCLES = 40000 # of the run before mcycle counts, at most: some 25,000 measured
                     # (2026-12-24, soc_sim), in which the image clears its .bss
RELEASE = 2          # cycles from a tick's edge to a release the unit can select
CLAIM = 25           # cycles a start is logged after its claim, at the least
FIRM_AGAIN_CYCLES = 200 # and when the instance due was being started as the one that ended
                       # came: the rest of its start adds, 175 measured (2027-01-02, ULX3S)
ADMIT = 150          # cycles an optional start is logged after its admission, at the most
START, END, PEND, DL = 0, 1, 2, 3
BEFORE_START = 0xffffffff   # the cycle CheckEDF.c gives a release before the start
MASK = 0x1ffffff     # the bits of a time in the trace
FIRM_ENTRY = 50      # cycles from an idle processor to an optional instance's test, at most
FIRM_TEST = 150      # cycles from there to the end of the test, at the least: 208 to the
                     # start of the instance (2027-01-01, CheckMKDMW on the ULX3S)
FIRM_IDLE = 40       # ticks in which the kernel has tested every optional instance waiting
FIRM_SLACK = 30      # ticks by which its test may be stricter than the model's
FIRST_ARRIVAL = 20   # EDF_START_LEAD in sw/edf/edf.h; 0 with CheckConfig's bit 9


def parse(lines):
    dumps, symbols = {}, {}
    for line in lines:
        parts = line.split()
        if len(parts) == 4 and parts[0] == "dump":
            dumps.setdefault(parts[1], []).append(int(parts[3], 16))
        elif len(parts) >= 2 and parts[0].isdigit() and parts[1] == "cycles":
            symbols["cycles"] = int(parts[0])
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
    if config >> 9 & 1 and "LateReleases" not in symbols:
        sys.exit("check_edf.py: an image over Escapement's kernel (CheckConfig's bit 9): "
                 "no --symbol LateReleases on the input")
    if len({"CheckFirm" in dumps, "LeastCycles" in dumps, "CheckShare" in symbols}) > 1:
        sys.exit("check_edf.py: (m,k)-firm tasks: --dump CheckFirm, --dump LeastCycles and "
                 "--symbol CheckShare go together")
    lead, ties = config & 0xff, bool(config >> 8 & 1)
    global TICK
    TICK = config >> 16 or TICK

    dm = bool(config >> 10 & 1)

    # Whether an instance, given as (slot, instance), comes before another, and whether
    # it preempts it.
    def earlier(a, b):
        if dm:
            return (tasks[a[0]][1], a[0]) < (tasks[b[0]][1], b[0])
        return before(a[1][1], b[1][1])

    def preempts(a, top):
        return earlier(a, top) or (not dm and ties and a[1][1] == top[1][1])

    raw = dumps["CheckTasks"]
    tasks = [tuple(raw[3 * i:3 * i + 3]) for i in range(len(raw) // 3)]
    tasks = [t for t in tasks if t[1]]
    count = dumps["TraceCount"][0]
    trace = dumps["Trace"]
    if count >= len(trace) // 2:
        print(f"note: the trace is full, {count} events")
        count = len(trace) // 2
        symbols.pop("cycles", None)   # what follows it is not known
    elif "cycles" not in symbols:
        print("note: no \"N cycles\" on the input, the end of the run is not checked")
    events = []
    for n in range(count):
        word = trace[2 * n + 1]
        kind, slot, flag, value = word >> 30, word >> 26 & 0xf, word >> 25 & 1, word & MASK
        if kind == DL:
            # The deadline of the instance the event before started, at its time.
            if events and events[-1][1] == START:
                events.append((events[-1][0], DL, slot, events[-1][3], value))
            continue
        events.append((value, kind, slot, trace[2 * n], flag))
    if not events:
        sys.exit("check_edf.py: no event in the trace")
    firm = dumps.get("CheckFirm")
    if firm:
        share = symbols["CheckShare"]
        firm = [tuple(firm[3 * i:3 * i + 3]) for i in range(len(tasks))]
    errors = []
    # The cycle of the tick 0's edge, at the latest the events allow; the edge of tick t
    # is then base + TICK * t at the latest, which makes a delay the shortest it can be.
    # A release before the start, logged at the cycle BEFORE_START, places none.
    placed = [cycle - TICK * t for t, _, _, cycle, _ in events if cycle != BEFORE_START]
    if not any(e[1] == START for e in events):
        sys.exit("check_edf.py: no start in the trace")
    base = min(placed)

    def error(text):
        if len(errors) < 30:
            errors.append(text)

    # Instances: slot -> list of [arrival, deadline, start, end, release].
    instances = {s: [] for s in range(len(tasks))}
    # The optional ones, with the tick at which the processor first fell idle since.
    optional = {s: [] for s in range(len(tasks))}
    first_arrival = 0 if config >> 9 & 1 else FIRST_ARRIVAL

    def mandatory(s, i):
        m, k, _ = firm[s]
        i %= k
        return i == -(-i * m // k) * k // m

    def firm_end(slot, d, t, soonest=False):
        # When the optional instance of the slot would end, tested at tick t; soonest, as
        # the kernel counts under EDF_DM, event-driven tasks released at once.
        work = firm[slot][2]
        for s, (period, dl, _) in enumerate(tasks):
            wcet = firm[s][2]
            if s == slot:
                continue
            if period:
                i = max(0, (t - first_arrival) // period + 1)
                while (a := first_arrival + i * period) < d:
                    if mandatory(s, i):
                        work += min(wcet, d - a)
                    i += 1
            elif dm:
                work += wcet * -(-max(0, d - (t if soonest else max(t, last_dl[s]))) // dl)
        rest = work - max(0, tbs[0] - t)
        if not dm and share and rest > 0:
            work += rest * share / (256 - share)
        return t + work
    last_tick = events[-1][0]
    # The run's last tick, at the soonest: mcycle, stopped at reset, starts after the run.
    end_tick = max(last_tick, (symbols["cycles"] - START_CYCLES - base) // TICK
                   if "cycles" in symbols else 0)
    for s, (period, dl, _) in enumerate(tasks):
        if period:
            a = 0 if config >> 9 & 1 else FIRST_ARRIVAL
            n = 0
            while a <= end_tick:
                if firm is None or mandatory(s, n):
                    instances[s].append([a, a + dl, None, None, a - lead])
                else:
                    optional[s].append([a, a + dl, None, None, a, None])
                a += period
                n += 1
    # The total bandwidth server: its last deadline, each event-driven slot's last
    # deadline, and the tick a waiting release comes at.
    tbs = [0]
    last_dl = {s: 0 for s in range(len(tasks))}
    waiting = {s: None for s in range(len(tasks))}
    kept = {s: False for s in range(len(tasks))}
    counts = {"at once": 0, "waited": 0, "kept": 0, "lost": 0}

    def event_release(s, t):
        # A release, or a kept one at the end of the instance: at once or waiting.
        if before(t, last_dl[s]):
            waiting[s] = last_dl[s]
            counts["waited"] += 1
        else:
            release(s, t)
            counts["at once"] += 1

    def release(s, t):
        d = (t if dm else max(tbs[0], t)) + tasks[s][1]
        tbs[0] = last_dl[s] = d
        instances[s].append([t, d, None, None, t])

    def release_waiting(t):
        # At the tick's edge, in the order of the slots, as the unit takes one a cycle.
        for s in range(len(tasks)):
            if waiting[s] is not None and waiting[s] <= t:
                waiting[s] = None
                release(s, t)

    firm_counts = {"mandatory": 0, "admitted": 0, "not run": 0,
                   "come during a test": 0}
    oldest = {s: 0 for s in optional}   # the first optional instance not replaced yet
    idle = [None]          # the tick since which nothing runs nor is released
    ended = [0]            # the cycle at which the last task ended
    interrupted = {}       # id of the optional instances waiting as a mandatory one came:
                           # the cycles each had waited
    stack = []             # instances running, the top last
    longest = [0]          # the longest delay from due to start, in cycles
    should_since = {}      # id(instance) -> (tick, slot, instance, cycle) it became due
    overtaken = set()      # id of those due, then put off by one that came before their start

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

    def mark_due(t, cycle, limit=LATENCY_CYCLES):
        # The ready instances of the earliest deadline are due, when they preempt the
        # running task; an instance due before and no longer is timed afresh. One
        # released early is due from its arrival at the soonest.
        ready = released(t, strict=False)
        now = set()
        if ready:
            first = ready[0]
            for other in ready:
                if earlier(other, first):
                    first = other
            if not stack or preempts(first, stack[-1]):
                for s, inst in ready:
                    if not earlier(first, (s, inst)):
                        now.add(id(inst))
                        since = max(t, inst[0])
                        most = limit
                        if firm and config >> 9 & 1:
                            most = max(limit, FIRM_AGAIN_CYCLES if id(inst) in overtaken
                                       else FIRM_CYCLES)
                        should_since.setdefault(
                            id(inst), (since, s, inst,
                                       max(cycle, base + TICK * inst[0]), most))
        for key, (_, _, inst, _, _) in list(should_since.items()):
            if key not in now and inst[2] is None:
                overtaken.add(key)
                del should_since[key]

    def order(s, inst):
        # Of the optional instances waiting, the kernel tests the first by this.
        return (tasks[s][1] if dm else inst[1], s)

    def since_idle(inst):
        # The cycle from which an optional instance waits, the processor idle.
        return max(base + TICK * inst[0], ended[0])

    def waited(inst, t):
        # The cycles it waited so, up to tick t's edge.
        return base + TICK * t - since_idle(inst)

    def check_firm(t):
        # The optional instances waiting while the processor is idle.
        if stack or released(t, strict=False):
            # In an idle time too short for a test, the instance was not dropped.
            for s, insts in optional.items():
                for inst in insts[oldest[s]:oldest[s] + 1]:
                    if idle[0] is not None and inst[5] is not None and (
                            inst[5] >= idle[0] and waited(inst, t) <= FIRM_TEST):
                        inst[5] = None
            idle[0] = None
            return
        if idle[0] is None:
            idle[0] = t
        for s, insts in optional.items():
            while oldest[s] < len(insts) and t >= insts[oldest[s]][0] + tasks[s][0]:
                oldest[s] += 1
            for inst in insts[oldest[s]:oldest[s] + 1]:
                if inst[0] > t or inst[2] is not None:
                    continue
                if inst[5] is None:
                    inst[5] = t
                if (inst[5] >= idle[0] and t == inst[5] + FIRM_IDLE and
                        firm_end(s, inst[1], t, True) + FIRM_SLACK < inst[1]):
                    error(f"tick {t}: slot {s}, optional, arrived at {inst[0]}, deadline "
                          f"{inst[1]}, would end at {firm_end(s, inst[1], t):.0f} and has "
                          f"not started, the processor idle since {idle[0]}")

    def check_due(t):
        release_waiting(t)
        if firm:
            check_firm(t)
        mark_due(t, base + TICK * t)
        for key, (since, s, inst, _, _) in list(should_since.items()):
            if inst[2] is not None:
                del should_since[key]
            elif since <= t and t - since > LATENCY:
                error(f"tick {t}: slot {s}, released at {inst[0]}, deadline {inst[1]}, "
                      f"due since {since}, has not started")
                del should_since[key]

    prev_t = events[0][0]
    for t, kind, slot, cycle, flag in events:
        for tick in range(prev_t, t):
            check_due(tick)
        prev_t = max(prev_t, t)
        release_waiting(t)
        if kind == DL:
            if stack and stack[-1][0] == slot and stack[-1][1][1] & MASK != flag:
                error(f"tick {t}: slot {slot} starts with deadline {flag}, not "
                      f"{stack[-1][1][1]}")
            continue
        # Arrivals of this tick already released, and due if they come first.
        if cycle >= base + TICK * t + RELEASE:
            mark_due(t, base + TICK * t)
        if kind == PEND:
            # A release of an event-driven task; the flag tells that the unit found the
            # slot active, which must be when an instance of it has not ended.
            active = any(i[3] is None for i in instances[slot])
            if bool(flag) != active:
                error(f"tick {t}: slot {slot} released, found "
                      f"{'active' if flag else 'inactive'} by the unit, not by the model")
            if active or waiting[slot] is not None:
                counts["lost" if kept[slot] else "kept"] += 1
                kept[slot] = True
            else:
                event_release(slot, t)
                # Due from the release, not from the tick's edge, but one before the start.
                mark_due(t, cycle if cycle != BEFORE_START else base + TICK * t)
            continue
        if kind == START:
            if True:
                cands = [i for i in instances[slot] if i[2] is None and i[0] <= t]
                if firm and tasks[slot][0]:
                    firm_counts["mandatory" if cands else "admitted"] += 1
                if firm and cands and tasks[slot][0] and not stack:
                    # An optional instance waits, its test begun: if it starts later, this
                    # one came during a test.
                    for s, insts in optional.items():
                        for i in insts[oldest[s]:oldest[s] + 1]:
                            if i[2] is None and i[0] < cands[0][0] and (
                                    waited(i, cands[0][0]) > FIRM_ENTRY):
                                interrupted[id(i)] = waited(i, cands[0][0])
                if firm and not cands:
                    cands = [i for i in optional[slot]
                             if i[2] is None and i[0] <= t < i[0] + tasks[slot][0]]
                    if cands:
                        inst = cands[0]
                        firm_counts["come during a test"] += id(inst) in interrupted
                        # Too soon after the last end for a test: this one was admitted
                        # before the task that ended came, and put off by it.
                        early = (interrupted.get(id(inst), 0) > FIRM_TEST and
                                 cycle - ended[0] < FIRM_TEST)
                        for s, insts in optional.items():
                            for i in insts[oldest[s]:oldest[s] + 1]:
                                if i is inst or i[2] is not None or i[0] > t:
                                    continue
                                if order(s, i) > order(slot, inst):
                                    # Not tested yet, if this one waited as soon as it.
                                    if i[5] is not None and inst[0] <= i[5]:
                                        i[5] = None
                                elif (not early and since_idle(i) <= since_idle(inst) and
                                      (i[5] is None or idle[0] is None or
                                       i[5] >= idle[0]) and
                                      firm_end(s, i[1], t, True) + FIRM_SLACK < i[1]):
                                    error(f"tick {t}: slot {slot}, optional, starts before "
                                          f"slot {s}'s, of deadline {i[1]}, which had room")
                        if stack:
                            error(f"tick {t}: slot {slot}, optional, starts over slot "
                                  f"{stack[-1][0]}")
                        for s, other in released(t, strict=True, by=cycle - ADMIT):
                            if early and other[0] > inst[0]:
                                continue
                            error(f"tick {t}: slot {slot}, optional, starts while slot {s} "
                                  f"(deadline {other[1]}) waits")
                        if firm_end(slot, inst[1], t) >= inst[1]:
                            error(f"tick {t}: slot {slot}, optional, starts, to end at "
                                  f"{firm_end(slot, inst[1], t):.0f}, past its deadline "
                                  f"{inst[1]}")
                        instances[slot].append(inst)
                if not cands:
                    error(f"tick {t}: slot {slot} starts with no instance released")
                    continue
                inst = cands[0]
                if len(cands) > 1:
                    error(f"tick {t}: slot {slot} has {len(cands)} instances released")
            for s, other in released(t, strict=True, by=cycle - CLAIM):
                if other is not inst and earlier((s, other), (slot, inst)):
                    error(f"tick {t}: slot {slot} (deadline {inst[1]}) starts while slot "
                          f"{s} (deadline {other[1]}) waits")
            if stack and not preempts((slot, inst), stack[-1]):
                error(f"tick {t}: slot {slot} (deadline {inst[1]}) preempts slot "
                      f"{stack[-1][0]} (deadline {stack[-1][1][1]})")
            due = should_since.get(id(inst))
            if due is not None:
                longest[0] = max(longest[0], cycle - due[3])
            if due is not None and cycle - due[3] > due[4]:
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
            ended[0] = cycle
            inst[3] = t
            if t > inst[1]:
                error(f"tick {t}: slot {slot} ends past its deadline {inst[1]}")
            if kept[slot]:
                kept[slot] = False
                event_release(slot, t)
            limit = LATENCY_CYCLES
            if config >> 9 & 1:
                limit = (EVENT_END_CYCLES if not tasks[slot][0] else
                         FIRM_END_CYCLES if firm else limit)
            mark_due(t, cycle, limit)

    for tick in range(prev_t, end_tick):
        check_due(tick)
    for s, insts in instances.items():
        for inst in insts:
            if inst[1] < end_tick - LATENCY and inst[3] is None:
                error(f"slot {s}: instance released at {inst[0]}, deadline {inst[1]}, "
                      "never ended")
    if symbols.get("Overruns", 0):
        error(f"overruns: {symbols['Overruns']}")
    if symbols.get("LateReleases", 0):
        error(f"{symbols['LateReleases']} releases with a tick's edge beside them: their "
              "time is in doubt")
    if symbols.get("RegisterFault", 0):
        error(f"the idle loop found register {symbols['RegisterFault']} of its list changed")
    if "RegisterChecks" in symbols and symbols["RegisterChecks"] == 0:
        error("the idle loop never checked its registers")

    if firm:
        firm_counts["not run"] = sum(1 for insts in optional.values() for i in insts
                                     if i[2] is None and i[1] < end_tick)
        print("(m,k)-firm instances: " + ", ".join(f"{n} {k}" for k, n in firm_counts.items()))
        for s, least in enumerate(dumps["LeastCycles"][:len(tasks)]):
            if instances[s] and least < tasks[s][2] * TICK * 3 // 4:
                error(f"slot {s}: an instance counted {least} cycles, its execution is "
                      f"{tasks[s][2] * TICK}")
        for name, n in firm_counts.items():
            if n == 0 and (name != "come during a test" or config >> 11 & 1):
                error(f"no instance {name}: the run does not test it")
    starts = sum(1 for e in events if e[1] == START)
    print(f"{len(events)} events over ticks {events[0][0]} to {last_tick}, {starts} starts, "
          f"checked to tick {end_tick}, "
          f"{len(tasks)} tasks; the longest start after due, {longest[0]} cycles")
    if any(counts.values()):
        print("event-driven releases: " + ", ".join(f"{n} {k}" for k, n in counts.items())
              + f"; the server's last deadline {tbs[0]}")
    if errors:
        for e in errors:
            print("error:", e)
        sys.exit(1)
    print("ok: every start, preemption, end and deadline as "
          + ("deadline-monotonic priorities order them" if dm else "EDF orders them")
          + (f", released {lead} ticks early" if lead else "")
          + (", the lower slot first among equals" if dm else
             ", ties preempt, as in Escapement" if ties else ", ties strict"))


if __name__ == "__main__":
    main()
