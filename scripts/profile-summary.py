#!/usr/bin/env python3
"""Summarise an `xctrace export` of a Time Profiler table: where the app's main thread
spent its time. Prints the heaviest functions by inclusive and self samples.

usage: profile-summary.py profile.xml [process-name]
"""
import collections
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]
proc = sys.argv[2] if len(sys.argv) > 2 else "Novelette"

ids = {}          # id -> element, for the export's id/ref de-duplication
def resolve(el):
    ref = el.get("ref")
    return ids[ref] if ref is not None else el

inclusive = collections.Counter()
selfc = collections.Counter()
ours_inclusive = collections.Counter()
# Who calls these: the chain of callers above each, to find where the time comes from.
WATCH = ["_os_log_impl", "swift_conformsToProtocolMaybeInstantiateSuperclasses", "updateFocusIfNeeded", "hostHeader"]
callers = {w: collections.Counter() for w in WATCH}
total = 0

for event, el in ET.iterparse(path, events=("end",)):
    if el.get("id") is not None:
        ids[el.get("id")] = el
    if el.tag != "row":
        continue
    thread = next((resolve(c) for c in el if c.tag == "thread"), None)
    fmt = thread.get("fmt", "") if thread is not None else ""
    if "Main Thread" not in fmt or not (f"({proc}," in fmt or f"({proc} " in fmt):
        continue
    bt = next((resolve(c) for c in el if c.tag in ("backtrace", "tagged-backtrace")), None)
    if bt is None:
        continue
    if bt.tag == "tagged-backtrace":
        bt = resolve(next(c for c in bt if c.tag == "backtrace"))
    frames = [resolve(f) for f in bt if f.tag == "frame"]
    names = [f.get("name") or f.get("addr", "?") for f in frames]
    if not names:
        continue
    total += 1
    for w in WATCH:
        i = next((k for k, n in enumerate(names) if w in n), None)
        if i is not None:
            chain = [n for n in names[i + 1:] if not n.startswith(("0x", "<dedup", "objc_", "swift_", "__swift"))][:6]
            callers[w][" < ".join(c[:70] for c in chain)] += 1
    selfc[names[0]] += 1
    for n in set(names):
        inclusive[n] += 1
    # The innermost frame of our own code (binary named after the app) in each sample.
    for f in frames:
        b = next((resolve(c) for c in f if c.tag == "binary"), None)
        if b is not None and b.get("name", "").startswith(proc):
            ours_inclusive[f.get("name") or f.get("addr", "?")] += 1
            break
    # Rows are not cleared: later rows refer back to frames defined inside them.

ms = lambda n: f"{n:6d} ms"  # Time Profiler samples every 1 ms
print(f"main-thread samples for {proc}: {total} (~{total} ms)\n")
print("== heaviest self (leaf) ==")
for n, c in selfc.most_common(40):
    print(ms(c), n[:160])
print("\n== heaviest inclusive ==")
for n, c in inclusive.most_common(80):
    print(ms(c), n[:160])
print("\n== innermost app frame ==")
for n, c in ours_inclusive.most_common(40):
    print(ms(c), n[:160])

for w in WATCH:
    print(f"\n== callers of {w} ==")
    for chain, c in callers[w].most_common(8):
        print(ms(c), chain[:400])
