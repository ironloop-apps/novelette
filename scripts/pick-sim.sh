#!/usr/bin/env bash
# Print the UDID of an available simulator on the newest iOS runtime:
# an iPhone, with DEVICE=ipad / ipad-landscape the largest iPad, with DEVICE=ipad11 one that is
# 820 points wide.
set -euo pipefail
xcrun simctl list devices available -j | DEVICE="${DEVICE:-iphone}" python3 -c '
import json, os, re, sys
devs = json.load(sys.stdin)["devices"]
def ver(rt):
    m = re.search(r"iOS-(\d+)-(\d+)", rt)
    return (int(m[1]), int(m[2])) if m else (0, 0)
for rt in sorted((r for r in devs if "iOS" in r), key=ver, reverse=True):
    if os.environ["DEVICE"].startswith("ipad"):
        pads = [d for d in devs[rt] if d["name"].startswith("iPad Pro") and "13" in d["name"]] or [d for d in devs[rt] if d["name"].startswith("iPad")]
        if os.environ["DEVICE"] == "ipad11":
            pads = [d for d in devs[rt] if d["name"].startswith("iPad Air 11") or d["name"].startswith("iPad (")]
        if pads:
            pads.sort(key=lambda d: d["name"])
            print(pads[-1]["udid"]); print(rt, pads[-1]["name"], file=sys.stderr); break
        continue
    phones = [d for d in devs[rt] if d["name"].startswith("iPhone") and "Plus" not in d["name"] and "Max" not in d["name"] and "SE" not in d["name"]]
    if phones:
        phones.sort(key=lambda d: d["name"])
        d = phones[-1]
        print(d["udid"]); print(rt, d["name"], file=sys.stderr); break
else:
    sys.exit("no matching simulator found")
'
