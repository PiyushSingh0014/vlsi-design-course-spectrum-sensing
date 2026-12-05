#!/usr/bin/env python3
"""
compare_runs.py -- line up the DETECT lists of two or more HE-MCWSS runs.

    python3 asic/scripts/compare_runs.py asic/sim/rtl_sim.log \
                                         asic/sim/rtlmacro_sim.log \
                                         asic/sim/syn_sim.log

WHY THIS EXISTS.  Every round of this port has ended with two logs on a
screen and a human comparing eighteen-digit numbers by eye.  That is how
"the netlist gives the same wrong answer as last time" took three days to
become a fact instead of an impression.

It prints, per log: the detections, whether the five expected wb values are
present, the fusion period, and p_active.  Then it says which runs are
byte-identical in their DETECT list, which is the single question that
matters when you are bisecting.
"""
import re, sys, os

EXP = [5565, 26208, 69783, 113505, 156156]

DET  = re.compile(r"DETECT #(\d+)\s+wb=(\d+).*?phi=(\d+)\s+agree=([01x])")
PER  = re.compile(r"period\s*=\s*(\d+)\s*ns\s*=\s*(\d+)\s*cycles")
PACT = re.compile(r"p_active\s*:\s*(\S+)\s*/\s*(\S+)")
VERD = re.compile(r"\*\*\*\*\s+(\d+)\s+[Oo][Ff]\s+(\d+)\.\s+(PASS|FAIL)")

def parse(path):
    if not os.path.exists(path):
        return None
    txt = open(path, errors="replace").read()
    d = [(int(a), int(b), int(c), e) for a, b, c, e in DET.findall(txt)]
    p = PER.search(txt)
    a = PACT.search(txt)
    v = VERD.search(txt)
    return dict(path=path, det=d,
                cycles=int(p.group(2)) if p else None,
                pact=(a.group(1), a.group(2)) if a else None,
                verdict=v.group(0).strip() if v else "(no verdict line)")

def show(r):
    print("=" * 72)
    print(r["path"])
    print("=" * 72)
    if not r["det"]:
        print("  no DETECT lines -- run did not reach fusion, or the log is truncated")
    for n, wb, phi, ag in r["det"]:
        mark = "  <== expected" if wb in EXP else ""
        ratio = phi / wb if wb else 0.0
        print(f"  #{n:<3} wb={wb:<8} phi={phi:<7} agree={ag}  phi/wb={ratio:.5f}{mark}")
    miss = [e for e in EXP if e not in [d[1] for d in r["det"]]]
    print(f"  detections : {len(r['det'])}")
    print(f"  missing    : {miss if miss else 'none -- all five present'}")
    print(f"  p_active   : {r['pact']}")
    print(f"  period     : {r['cycles']} cycles")
    print(f"  verdict    : {r['verdict']}")
    print()

def main(paths):
    runs = [parse(p) for p in paths]
    runs = [r for r in runs if r]
    if not runs:
        print("no readable logs given"); return 1
    for r in runs:
        show(r)
    print("=" * 72)
    print(" DETECT-LIST IDENTITY")
    print("=" * 72)
    for i in range(len(runs)):
        for j in range(i + 1, len(runs)):
            same = runs[i]["det"] == runs[j]["det"]
            print(f"  {os.path.basename(runs[i]['path']):24s} vs "
                  f"{os.path.basename(runs[j]['path']):24s} : "
                  f"{'IDENTICAL' if same else 'DIFFERENT'}")
    print()
    print("  identical  -> the change between those two runs did not reach the output.")
    print("  different  -> it did.  That is the run pair to keep bisecting.")
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
