#!/usr/bin/env python3
# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
"""Check Escapement Forth on the SoC, simulated (sw/forth, fpga/soc_sim.cpp).

    tools/check_forth.py [--i2c | --accel | --display | --pins | --trace | --events | --linked]
                         [SOC_SIM [ELF]]

Types a session at the console through the UART and checks what comes back:

- the interpreter: arithmetic, a word defined and run;
- a word bound with EVERY to the task of 1 ms runs at each of its releases: about 50
  times in 50 ms of MS, which the slots' task preempts;
- a word that SPENDs 300 us on trial, whose budget is a tenth of 1 ms, is cut at each
  run and counted over its budget, and the other word keeps its rhythm;
- the pins: GPIO 25 driven high, then toggled, read back by PINS with GPIO 10, an
  input soc_sim holds high (--pins), as a button of the board;
- the two requests of escapement-forth's web page, answered apart from the text: the
  pins driven alone, GPIO 10 left out, and the slots, with the line half typed kept;
- no overrun, no byte the slots printed dropped.

With --i2c, the session is instead Escapement Forth's own examples, typed as they
are: i2c.fs, a scan of each port, then sht4x.fs, whose word reads the SHT4x on I2C1
every 100 ms and prints its measure every second. The SoC's I2C controllers have the
RP2350's registers (fpga/soc_i2c.v), and soc_sim puts the bench's devices on the buses:
the scans must find $3C, $44 and $53, and the measures read 21.5 C and about 45 %,
none bad. FORTH gives the checkout of escapement-forth (~/projects/escapement-forth).

--accel and --display are the other two steps of escapement-forth's web page, typed as
it types them: i2c.fs then adxl345.fs, whose measure must read 0, 0 and 998 mg, the
device flat, none bad; and i2c.fs, hub.fs and oled.fs, one word serving the SHT4x, the
ADXL345 and the display at $3C on one bus, whose values must read the same, with no
write of the display lost. hub.fs serves the bus every 10 ms on every chip, since
escapement-forth's pull request #64.

With --pins, the session is the words of fpga/BOARD-CHECKS.md's step 10, typed in
U-mode at the RP2350's addresses: the PWM taken out of reset and slice 4's channel B
given to GPIO 25, which soc_sim's log of the pins must then show high 250 cycles of
every 1,000; the edges of GPIO 10, a button soc_sim presses and lets go before the
session looks, kept in IO_BANK0's INTR1 until cleared; a frame through SPI0 looped
inside, then on its lines, where soc_sim's flash answers $FF to what is not its
identification. A few minutes.

With --trace, the session asks for the trace as the web page does, prints for 130 ms,
waits 50 ms with a word on the 1 ms task, then stops it. The events, read as the page
reads them, must tell each line's start and end, the clock at least each 60 ms of the
text, in the 50 ms the word's 50 runs, each 1 ms after the one before, nothing lost after
the first event, which says that what came before is unknown, and nothing once stopped.

With --linked, the session is that of a page over Bluetooth, which soc_sim's GPIO 9 says
it is (fpga/soc_link.v): the page asks for the trace, and not for the pins, which it does
once as it connects. The console must send them at once, then each time a word changes
one. Once the page is gone, GPIO 9 low, the pins and the trace stop, though the
word goes on, and do not start again for the next page before it asks; once it asks, it is
told the pins, though they did not change.

With --events, on a build of make machine MEXTRA=-DFORTH_EVENTS, the session is words run
on an event: signaled twice from the console, run once; signaled by a slot each
millisecond, run once in the 5 ms its server gives it; run after a time; and one that
never ends, cut at its budget of 500 us.

The SoC runs at about 32,000 cycles a second simulated: this takes some ten minutes,
twenty with --i2c or --accel, forty with --display.
"""

import os
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # python3 -I leaves it out
from soc_clock import soc_khz

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NM = os.environ.get("NM", "riscv64-elf-nm")


def symbol(elf, name):
    """The address of one of the image's symbols."""
    out = subprocess.run([NM, elf], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[2] == name:
            return int(parts[0], 16)
    sys.exit(f"{elf}: no symbol {name}")
CYCLES = 16_000_000
TIMEOUT = 6 * 3600   # seconds: a simulation stuck, not one slow on a busy machine

SESSION = [
    "1 2 + .",
    ": sq dup * ;",
    "7 sq .",
    "variable n",
    ": tk 1 n +! ;",
    "' tk 1 every",
    "0 n ! 50 ms n @ .",
    ": slow 300 spend ;",
    "' slow 1 every",
    "0 n ! 50 ms n @ .",
    "slots",
    "33554432 dup output high pins .",
    "33554432 toggle pins .",
    "33554432 high",
    "5 \x05\x066 + .",
    "overruns . dropped .",
]
PINS = "0x400"

EVENTS_CYCLES = 7_000_000
EVENTS_SESSION = [
    "variable n",
    ": w 1 n +! ;",
    "' w event",
    "16 signal 16 signal",
    "12 ms n @ .",
    ": tk 16 signal ;",
    "' tk 1 every",
    "0 n ! 15 ms n @ .",
    "0 stop 6 ms 0 n !",
    "16 8 after",
    "5 ms n @ .",
    "5 ms n @ .",
    ": stuck begin again ;",
    "' stuck event",
    "\x0e17 signal 3 ms",
    "\x0fslots",
    "overruns . dropped .",
]


FORTH = os.environ.get("FORTH", os.path.expanduser("~/projects/escapement-forth"))
I2C_CYCLES = 40_000_000
DISPLAY_CYCLES = 80_000_000
TRACE_CYCLES = 5_500_000
# Past the banner, whose ends of line --paced would take for answers: the stop of the
# trace would come two lines too early.
TRACE_AFTER = 200_000


TRACE_SESSION = [
    ": tk 1 drop ;",
    ": text 400 0 do i . loop ;",
    "\x0etext",
    "' tk 1 every",
    "50 ms",
    "1 2 + .",
    "\x0foverruns . dropped .",
]


def check_trace(raw, errors, expect):
    """The events among the console's bytes: 0x1C and 3 bytes, anywhere."""
    events, last, at = [], None, 0
    while (at := raw.find(b"\x1c", at)) >= 0 and at + 4 <= len(raw):
        e = int.from_bytes(raw[at + 1:at + 4], "big")
        now = e & 0x7FFFF
        last = now if last is None else last + ((now - last + 0x40000) & 0x7FFFF) - 0x40000
        events.append((e >> 21, e >> 19 & 3, last))
        at += 4
    start, end, over, tick, line, line_end, lost = range(7)
    kinds = [k for k, _, _ in events]
    if not kinds or kinds[0] != lost or kinds.count(lost) != 1:
        errors.append(f"trace: {kinds.count(lost)} events lost, not the first alone")
    # Four lines, the end of the last perhaps not sent when the trace is stopped.
    marks = [i for i, k in enumerate(kinds) if k in (line, line_end)]
    if [kinds[i] for i in marks][:7] != [line, line_end] * 3 + [line] or len(marks) > 8:
        errors.append("trace: not the four lines typed, one after the other")
        return
    stopped = raw.rfind(b"overruns .")   # an event within its echo would hide it
    if stopped < 0 or b"\x1c" in raw[stopped:]:
        errors.append("trace: events after the page said to stop")
    # A text of some 130 ms with no slot: the clock alone, each 50 ms.
    text = [t for _, _, t in events[marks[0]:marks[1] + 1]]
    quiet = max(b - a for a, b in zip(text, text[1:]))
    if tick not in kinds[marks[0]:marks[1]] or quiet > 60_000 or text[-1] - text[0] < 100_000:
        errors.append(f"trace: {quiet} us without an event in a text of {text[-1] - text[0]}")
    inside = events[marks[4]:marks[5]]
    if any(b[2] < a[2] for a, b in zip(events, events[1:])):
        errors.append("trace: a time goes back")
    runs = [(k, t) for k, period, t in inside if k in (start, end, over) and period == 0]
    if any(a[0] == b[0] for a, b in zip(runs, runs[1:])) or over in kinds:
        errors.append("trace: starts and ends do not alternate, or a run over its budget")
    starts = [t for k, t in runs if k == start]
    gaps = [b - a for a, b in zip(starts, starts[1:])]
    if not 48 <= len(starts) <= 52 or any(not 950 <= g <= 1050 for g in gaps):
        errors.append(f"trace: {len(starts)} runs in 50 ms, {min(gaps, default=0)} to "
                      f"{max(gaps, default=0)} us apart, not about 50 each 1,000")
    expect(r"^1 2 \+ \. 3  ok$", "the console, traced")
    expect(r"^overruns \. dropped \. 0 0  ok$", "no overrun, nothing dropped")
    print(f"trace: {len(events)} events, {len(starts)} runs, {min(gaps, default=0)} to "
          f"{max(gaps, default=0)} us apart")


# A page over Bluetooth, GPIO 25 toggled each 10 ms: there to the end, or gone at
# LINKED_UNTIL_MS with another, which asks for nothing, at LINKED_AGAIN_MS.
LINKED_MS = 107
LINKED_UNTIL_MS = 64
LINKED_AGAIN_MS = 72
# Bytes the console ignores, some 3.5 ms at 115,200 baud.
PAUSE = "\0" * 40
# The page sends a line before it asks for the trace, as the web page does.
LINKED_SESSION = [
    "33554432 output",
    "\x0e: led 33554432 toggle ;",
    "' led 10 every",
    "1 2 + .",
]

# The page asks for the pins and leaves while the 40 ms run (after CR, --paced goes on).
# Another comes, and its line waits for the end of the 40 ms.
LINKED_BACK_MS = 91
LINKED_BACK_SESSION = [
    "\x0e33554432 dup output high",
    "\x05cr 40 ms",
    PAUSE * 3 + "1 2 + .",
    "\x0e3 4 + .",
]


def check_linked(raw, errors, expect):
    """The frames of the pins, sent unasked, and the text around them. Returns how many
    there are, and the milliseconds from the trace's first event to its last."""
    plain = re.sub(rb"\x1c[\s\S]{3}", b"", raw)
    told = [int(n) for n in re.findall(rb"\x1ep (\d+) \x1f", plain)]
    if not told or told[0] != 0:
        errors.append(f"the pins: {told[:1]} first, not 0 as the page comes")
    if any(a == b for a, b in zip(told, told[1:])) or set(told) - {0, 33554432}:
        errors.append(f"the pins: {told}, not GPIO 25 alone, changed each time")
    expect(r"^1 2 \+ \. 3  ok$", "the console, with a page")
    times = [int.from_bytes(b, "big") & 0x7FFFF
             for b in re.findall(rb"\x1c([\s\S]{3})", raw)]
    span = sum((b - a) & 0x7FFFF for a, b in zip(times, times[1:]))
    return len(told), span / 1000


def run(sim, elf, lines, cycles, extra=(), raw=False):
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as f:
        f.write("".join(line + "\r" for line in lines))
        script = f.name
    try:
        result = subprocess.run([sim, elf, "--input", script, "--paced", "--cycles", str(cycles),
                                 *extra],
                                capture_output=True, timeout=TIMEOUT)
    finally:
        os.unlink(script)
    if raw:
        return result.stdout
    out = result.stdout.decode(errors="replace").replace("\r", "")
    print(out, end="")
    return out


def example(name):
    with open(os.path.join(FORTH, "examples", name)) as f:
        return f.read().splitlines()


def check_events(out, errors, expect):
    # Two signals of the console before the 1 ms slot looks: one run, a second one due
    # within 12 ms, two of the server's 5 and the rest.
    expect(r"^12 ms n @ \. 1  ok$", "two signals from the console, one run")
    # Signaled every millisecond, an entry runs once in the server's 5: 15 ms, 3 or 4.
    m = expect(r"^0 n ! 15 ms n @ \. (\d+)  ok$", "an entry signaled by a slot")
    if m and not 3 <= int(m.group(1)) <= 4:
        errors.append(f"signaled each ms, {m.group(1)} runs in 15 ms, not 3 or 4")
    counts = re.findall(r"^5 ms n @ \. (\d+)  ok$", out, re.M)
    if counts != ["0", "1"]:
        errors.append(f"AFTER 8 ms: {counts} runs after 5 and 10 ms, not 0 then 1")
    m = expect(r"^17 stuck event runs 1 max (\d+) over 1 $", "a word stuck, cut")
    if m and not 500 <= int(m.group(1)) <= 565:
        errors.append(f"a word stuck cut at {m.group(1)} us, not within 13 % of 500")
    expect(r"^overruns \. dropped \. 0 0  ok$", "no overrun, nothing dropped")


def check_i2c(out, errors, expect):
    for port in (0, 1):
        expect(rf"^{port} i2c-scan 3c 44 53 3 found$", f"the scan of I2C{port}")
    shows = re.findall(r"(-?\d+\.\d\d)C  (\d+\.\d\d)%  (\d+) bad$", out, re.M)
    if len(shows) < 2:
        errors.append(f"sht4x: {len(shows)} measures shown, not 2 or more")
    for t, h, bad in shows:
        # 21.50 C and 45 % in the device; sht4x.fs's integer arithmetic rounds down
        if not 21.45 <= float(t) <= 21.50 or not 44.5 <= float(h) <= 46 or bad != "0":
            errors.append(f"sht4x: {t} C, {h} %, {bad} bad; not 21.5 C, about 45 %, 0 bad")
    expect(r"^overruns \. dropped \. 0 0  ok$", "no overrun, nothing dropped")


def check_accel(out, errors):
    shows = re.findall(r"^(-?\d+) (-?\d+) (-?\d+) mg  (\d+) bad$", out, re.M)
    if len(shows) < 2:
        errors.append(f"adxl345: {len(shows)} measures shown, not 2 or more")
    for x, y, z, bad in shows:
        if (int(x), int(y), int(z), int(bad)) != (0, 0, 998, 0):
            errors.append(f"adxl345: {x} {y} {z} mg, {bad} bad; not 0 0 998, 0 bad")


def check_display(out, errors):
    m = re.search(r"^temp @ \. humid @ \. ax @ \. ay @ \. az @ \. bad @ \. lost @ \. "
                  r"(-?\d+) (-?\d+) (-?\d+) (-?\d+) (-?\d+) (\d+) (\d+)  ok$", out, re.M)
    if not m:
        errors.append("hub: the values were not printed")
        return
    temp, humid, x, y, z, bad, lost = map(int, m.groups())
    if not 2145 <= temp <= 2150 or not 4450 <= humid <= 4600:
        errors.append(f"hub: {temp} and {humid} hundredths, not 21.5 C and about 45 %")
    if (x, y, z) != (0, 0, 998) or bad or lost:
        errors.append(f"hub: {x} {y} {z} mg, {bad} bad, {lost} writes lost")


PINS_SESSION = [
    "$40020000 constant resets",
    "$10000 resets $3000 + !",
    "$400a8050 constant slice",
    "$80 slice 4 + !   999 slice $10 + !",
    "250 16 lshift slice $c + !",
    "4 $400280cc !   1 slice !",
    "5 ms",
    "$40028234 @ .",
    "-1 $40028234 !   $40028234 @ .",
    "$40000 resets $3000 + !",
    "2 $40080010 !   7 $40080000 !   3 $40080004 !",
    "$a5 $40080008 !   $40080008 @ .",
    "2 $40080004 !",
    "$a5 $40080008 !   $40080008 @ .",
    "5 $400280cc !",
    "overruns . dropped .",
]


def check_pins(out, log, errors, expect):
    # INTR1: GPIO 10 to 15's levels low, $111111 above the two pins the board lacks,
    # and GPIO 10's two edges, $c more in its four bits.
    expect(r"^\$40028234 @ \. 286334208  ok$", "GPIO 10's two edges kept in INTR1")
    expect(r"^-1 \$40028234 !   \$40028234 @ \. 286331136  ok$", "INTR1 cleared")
    frames = re.findall(r"^\$a5 \$40080008 !   \$40080008 @ \. (\d+)  ok$", out, re.M)
    if frames != ["165", "255"]:
        errors.append(f"SPI0: {frames} read, not 165 looped inside then 255 from its lines")
    final = expect(r"^overruns \. dropped \. (\d+) (\d+)  ok$", "overruns and dropped")
    if final and final.groups() != ("0", "0"):
        errors.append(f"overruns {final.group(1)}, dropped {final.group(2)}, not 0 and 0")
    # GPIO 25 in the log: each time high and each time low between two changes, but
    # the first time high, the slice still stopped, its counter at 0, below CC, and
    # the last, which the pin given back to SIO ends.
    spans, level, since = {0: [], 1: []}, 0, None
    for line in log.splitlines():
        cycle, value = line.split()
        bit = int(value, 16) >> 25 & 1
        if bit != level:
            if since is not None:
                spans[level].append(int(cycle) - since)
            level, since = bit, int(cycle)
    high, low = spans[1][1:-1], spans[0][:-1]
    if len(high) < 50 or set(high) != {250} or set(low) != {750}:
        errors.append(f"PWM: GPIO 25 high {len(high)} times, for {sorted(set(high))} "
                      f"cycles, low for {sorted(set(low))}; not 250 and 750")
    return len(high)


def main():
    args = sys.argv[1:]
    pins = "--pins" in args
    args = [a for a in args if a != "--pins"]
    i2c = "--i2c" in args
    accel = "--accel" in args
    display = "--display" in args
    faults = "--faults" in args
    trace = "--trace" in args
    events = "--events" in args
    linked = "--linked" in args
    args = [a for a in args if a not in ("--linked", "--events", "--i2c", "--accel", "--display",
                                         "--faults", "--trace")]
    sim = args[0] if len(args) > 0 else os.path.join(ROOT, "fpga/build-sim/soc_sim")
    elf = args[1] if len(args) > 1 else os.path.join(ROOT, "sw/forth/build/forth.elf")
    errors = []

    def expect(pattern, what):
        m = re.search(pattern, out, re.M)
        if not m:
            errors.append(f"{what}: no line matches {pattern!r}")
        return m

    if pins:
        with tempfile.NamedTemporaryFile("w", suffix=".log", delete=False) as f:
            log = f.name
        try:
            out = run(sim, elf, PINS_SESSION, 3_500_000,
                      ("--gpio-log", log, "--pins-at", "100000", "0x400",
                       "--pins-at", "150000", "0"))
            with open(log) as f:
                periods = check_pins(out, f.read(), errors, expect)
        finally:
            os.unlink(log)
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print(f"ok: in U-mode, the PWM on GPIO 25 for {periods} periods, a quarter high, "
              "a button's edges kept, SPI0 looped inside and on its lines")
        return
    if events:
        data = run(sim, elf, EVENTS_SESSION, EVENTS_CYCLES,
                   ["--input-after", str(TRACE_AFTER)], raw=True)
        # The stuck word's instance in the trace, of kind 7, started then cut.
        instances = [(b[0] >> 5, b[0] >> 3 & 3)
                     for b in re.findall(rb"\x1c([\s\S]{3})", data) if b[0] >> 5 == 7]
        if instances != [(7, 0), (7, 2)]:
            errors.append(f"the trace: {instances} for the word stuck, not its start and cut")
        out = re.sub(rb"\x1c[\s\S]{3}", b"", data).decode(errors="replace").replace("\r", "")
        print(out, end="")
        check_events(out, errors, expect)
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: words run on an event: signaled from the console and from a slot, once "
              "in the server's 5 ms, after a time, and one stuck cut at its budget")
        return
    if linked:
        khz = soc_khz()
        byte = khz * 10_000 // 115_200   # cycles
        until, again_at = LINKED_UNTIL_MS * khz, LINKED_AGAIN_MS * khz
        there = ["--input-after", str(TRACE_AFTER), "--pins", "0x200"]
        seen = []
        for gone in ([], ["--pins-at", str(until), "0",
                          "--pins-at", str(again_at), "0x200"]):
            data = run(sim, elf, LINKED_SESSION, LINKED_MS * khz, there + gone, raw=True)
            out = re.sub(rb"\x1c[\s\S]{3}|\x1e[^\x1f]*\x1f", b"", data)
            out = out.decode(errors="replace").replace("\r", "")
            seen.append(check_linked(data, errors, expect))
        (told, span), (told_gone, span_gone) = seen
        print(f"the pins told {told} times in {span:.0f} ms, and {told_gone} in "
              f"{span_gone:.0f} with the page gone midway")
        # The page has the trace from its first line, after the banner, to its leaving.
        most = (until - TRACE_AFTER) / khz + 2
        if told < 8 or told_gone < 3 or not most * 0.6 <= span_gone <= most < span:
            errors.append(f"not to the end, then until the page left, {most:.0f} ms at most")
        if told_gone > (until - TRACE_AFTER) / (10 * khz) + 2:
            errors.append(f"the pins told {told_gone} times to a page that left")
        typed = TRACE_AFTER + len("".join(LINKED_BACK_SESSION[:2])) * byte
        data = run(sim, elf, LINKED_BACK_SESSION, LINKED_BACK_MS * khz, there +
                   ["--pins-at", str(typed + len(PAUSE) * byte), "0",
                    "--pins-at", str(typed + len(PAUSE) * 2 * byte), "0x200"], raw=True)
        text = re.sub(rb"\x1c[\s\S]{3}|\x1e[^\x1f]*\x1f", b"", data)
        out = text.decode(errors="replace").replace("\r", "")
        expect(r"^1 2 \+ \. 3  ok$", "the next page's first line, whole")
        expect(r"^3 4 \+ \. 7  ok$", "its second line")
        # The first page may be told once unasked, before it asks: only the next one counts.
        first, _, after = re.sub(rb"\x1c[\s\S]{3}", b"", data).partition(b"1 2 + .")
        told, again = (re.findall(rb"\x1ep (\d+) \x1f", t) for t in (first, after))
        print("a page back: told", told, "then", again)
        if told[-1:] != [b"33554432"] or again != [b"33554432"]:
            errors.append("the pin high not told to the first page, then once to the next")
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: a page over Bluetooth gets the pins as they change, unasked, while there")
        return
    if accel or display:
        if accel:
            lines = example("i2c.fs") + example("adxl345.fs") + ["2500 ms", "overruns . dropped ."]
        else:
            lines = example("i2c.fs") + example("hub.fs") + example("oled.fs") + \
                    ["2500 ms", "temp @ . humid @ . ax @ . ay @ . az @ . bad @ . lost @ .",
                     "overruns . dropped ."]
        out = run(sim, elf, lines, DISPLAY_CYCLES if display else I2C_CYCLES)
        (check_accel if accel else check_display)(out, errors)
        expect(r"^overruns \. dropped \. 0 0  ok$", "no overrun, nothing dropped")
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: " + ("i2c.fs and adxl345.fs" if accel else "i2c.fs, hub.fs and oled.fs") +
              ", unchanged, on the SoC's I2C")
        return
    if faults:
        # The Forth in U-mode with CRASH (make UEXTRA=-DCHECK_FAULTS): a store to the
        # kernel's part of the SRAM faults at the console, at its start then just below
        # the U-mode region (forth_u.ld's _OSEndRAM), then in a slot; each time the
        # console goes on.
        low = str(0x20000100)
        below = str(symbol(elf, "_OSEndRAM") - 4)
        lines = ["1 2 + .", low + " crash", "1 2 + .", below + " crash", "1 2 + .",
                 ": bad " + low + " crash ;",
                 "' bad 1 every", "20 ms", "slots", "3 4 + .",
                 ": stuck hang ;", "' stuck 10 every", "40 ms", "slots", "5 6 + .",
                 "overruns . dropped ."]
        out = run(sim, elf, lines, 9_000_000)
        expect(r"^fault 0x00000007 at 0x[0-9a-f]{8} at the console$", "the console's fault")
        expect(r"abort aborted", "the console started again, its stacks emptied")
        expect(r"^fault 0x00000007 at 0x[0-9a-f]{8} in a slot, its word stopped$",
               "the slot's fault")
        expect(r" bad trial .*failed: stalled$", "the word stopped, its error FORTH_STALLED")
        expect(r"^3 4 \+ \. 7  ok$", "the console after both")
        expect(r"^a slot's task spent half its period, its word stopped$",
               "the slot's task stuck in HANG, cut at the kernel's budget")
        expect(r" stuck trial .*failed: stalled$", "the stuck word stopped")
        expect(r"^5 6 \+ \. 11  ok$", "the console after the cut")
        final = expect(r"^overruns \. dropped \. (\d+) (\d+)  ok$", "overruns and dropped")
        if final and final.groups() != ("0", "0"):
            errors.append(f"overruns {final.group(1)}, dropped {final.group(2)}, not 0 and 0")
        if len(re.findall(r"^fault 0x00000007 at 0x[0-9a-f]{8} at the console$", out,
                          re.M)) != 2:
            errors.append("not two faults at the console, at the SRAM's start and below "
                          "the U-mode region")
        if len(re.findall(r"^fault ", out, re.M)) != 3:
            errors.append("not three faults said")
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: U-mode, two faults at the console, at the SRAM's start and below the "
              "U-mode region, and one in a slot, each stopped there, "
              "and a slot's word stuck, cut at the kernel's budget")
        return
    if i2c:
        lines = example("i2c.fs") + ["0 i2c-scan", "1 i2c-scan"] + example("sht4x.fs") + \
                ["2500 ms", "overruns . dropped ."]
        out = run(sim, elf, lines, I2C_CYCLES)
        check_i2c(out, errors, expect)
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: i2c.fs and sht4x.fs, unchanged, on the SoC's I2C")
        return
    if trace:
        data = run(sim, elf, TRACE_SESSION, TRACE_CYCLES,
                   ["--input-after", str(TRACE_AFTER)], raw=True)
        out = re.sub(rb"\x1c[\s\S]{3}", b"", data).decode(errors="replace").replace("\r", "")
        print(out, end="")
        check_trace(data, errors, expect)
        for e in errors:
            print("error:", e)
        if errors:
            sys.exit(1)
        print("ok: the trace, as the web page reads it")
        return
    out = run(sim, elf, SESSION, CYCLES, ("--pins", PINS))

    expect(r"^Escapement Forth$", "the greeting")
    expect(r"^1 2 \+ \. 3  ok$", "arithmetic")
    expect(r"^7 sq \. 49  ok$", "a word defined")
    counts = re.findall(r"^0 n ! 50 ms n @ \. (\d+)  ok$", out, re.M)
    if len(counts) != 2:
        errors.append(f"the two counts of 50 ms: {len(counts)} found")
    else:
        for k, n in enumerate(map(int, counts)):
            if not 48 <= n <= 52:
                errors.append(f"count {k + 1}: tk ran {n} times in 50 ms, not about 50")
    slow = expect(r"^1 1000us slow trial runs (\d+) max (\d+) over (\d+)", "slow's entry")
    if slow:
        runs, longest, over = map(int, slow.groups())
        if over != runs or runs < 40:
            errors.append(f"slow: {over} of {runs} runs over its budget, not all of 40 or more")
        if longest > 130:
            errors.append(f"slow: a run of {longest} us, past its budget of 100 by more "
                          "than the check's step")
    expect(r"^33554432 dup output high pins \. 33555456  ok$", "GPIO 25 high, GPIO 10 in")
    expect(r"^33554432 toggle pins \. 1024  ok$", "GPIO 25 toggled low")
    expect(r"^5 \x1ep 33554432 \x1f\x1es \d+ \d+ \n"
           r"0 \d+ \d+ \d+ \d+ \d+ \d+ tk \n1 \d+ \d+ \d+ \d+ \d+ \d+ slow [^\x1f]*\x1f"
           r"6 \+ \. 11  ok$", "the pins and the slots, as the web page asks for them")
    final = expect(r"^overruns \. dropped \. (\d+) (\d+)  ok$", "overruns and dropped")
    if final and final.groups() != ("0", "0"):
        errors.append(f"overruns {final.group(1)}, dropped {final.group(2)}, not 0 and 0")
    if errors:
        for e in errors:
            print("error:", e)
        sys.exit(1)
    print("ok: the console, a word on the 1 ms task, one cut at its budget, the pins")


if __name__ == "__main__":
    main()
