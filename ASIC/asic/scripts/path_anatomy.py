#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  path_anatomy.py -- take a Genus/Innovus timing report apart and say WHERE
#  the period actually goes.
#
#      python3 asic/scripts/path_anatomy.py asic/syn/rpt/syn_10_timing_setup.rpt
#      python3 asic/scripts/path_anatomy.py a.rpt b.rpt        # compare two runs
#
#  WHY.  "WNS is -1262 ps" tells you that you missed.  It does not tell you
#  whether you missed on LOGIC (too many levels of adder between two flops --
#  fix it in the RTL, by pipelining) or on WIRE (an unplaced 4 mm2 die with 40
#  macros in it -- fix it in the floorplan, and re-synthesising will not help).
#  Those two diagnoses lead to completely different next weeks, and the
#  difference is visible in the report if you add up the right columns.
#
#  Reads the FIRST path in the report, which is the worst one.
# -----------------------------------------------------------------------------
import re, sys, os
from collections import defaultdict

HDR = re.compile(r"^\s{2,}([A-Za-z][A-Za-z ]*?)\s*:([=+-])\s*(-?[0-9.]+)")


def parse(path):
    txt = open(path, encoding="utf-8", errors="replace").read()
    out = {"file": path, "rows": [], "head": {}, "title": "", "sections": 0,
           "picked": None, "clock_rows": []}

    m = re.search(r"^Path 1:.*$", txt, re.M)
    out["title"] = m.group(0).strip() if m else "(no 'Path 1:' line)"
    for k in ("Startpoint", "Endpoint", "Group", "Operating conditions",
              "Wireload mode", "Interconnect mode", "Area mode"):
        m = re.search(r"^\s*%s:\s*(.+)$" % k, txt, re.M)
        if m:
            out["head"][k] = m.group(1).strip()
    endpoint = out["head"].get("Endpoint", "")
    #  "Endpoint: (R) u_core/.../k3_r_reg[27]/D"  ->  the pin path only
    m = re.search(r"(\S+/\S+)\s*$", endpoint)
    endpin = m.group(1) if m else ""

    #  -------------------------------------------------------------------
    #  SECTIONS.  A -path_type full_clock report puts the EXPANDED LAUNCH
    #  CLOCK in its own table, ahead of the data path, each table fenced by
    #  its own '#-----' rule.  The first version of this parser stopped at
    #  the first closing fence, so on a full_clock report it measured the
    #  CLOCK path -- 2 levels, 257 ps of TLATNTSCAX2 -- and presented it as
    #  the critical path.  That is how you get "sum of cell arcs 257 ps"
    #  next to "data path 4110 ps" and should not believe either.
    #
    #  So: read every table in Path 1, then pick the one that ENDS AT THE
    #  ENDPOINT PIN.  Fall back to the table with the most delay in it.
    #  -------------------------------------------------------------------
    section = 0
    for line in txt.splitlines():
        if re.match(r"^Path [2-9]\d*:", line) or re.match(r"^Path 1[0-9]+:", line):
            break                      # Path 1 only; it is the worst one
        m = HDR.match(line)
        if m:
            key = m.group(1).strip()
            if key not in out["head"]:
                try:
                    out["head"][key] = float(m.group(3))
                except ValueError:
                    pass
        if line.startswith("#--"):
            section += 1
            continue
        if not line.startswith("  ") or line.startswith("#"):
            continue
        t = line.split()
        if len(t) < 11 or not re.match(r"^\(.*\)$", t[-1]):
            continue
        pin, rest = t[0], t[1:]

        def num(x):
            try:
                return float(x)
            except ValueError:
                return 0.0
        try:
            row = {
                "pin": pin, "loc": rest[-1], "section": section,
                "arrival": num(rest[-2]), "delay": num(rest[-3]),
                "trans": num(rest[-4]), "load": num(rest[-5]),
                "fanout": rest[-6], "cell": rest[-7], "edge": rest[-8],
                "arc": rest[-9],
            }
        except IndexError:
            continue
        out["rows"].append(row)

    out["sections"] = section
    groups = defaultdict(list)
    for r in out["rows"]:
        groups[r["section"]].append(r)

    pick = None
    if endpin:
        for sec, rs in groups.items():
            if any(r["pin"] == endpin for r in rs):
                pick = sec
                break
    if pick is None and groups:
        pick = max(groups, key=lambda s: sum(r["delay"] for r in groups[s]))
    out["picked"] = pick
    if pick is not None:
        out["clock_rows"] = [r for r in out["rows"] if r["section"] != pick]
        out["rows"] = groups[pick]
    return out


def report(p):
    rows = p["rows"]
    h = p["head"]
    print("=" * 74)
    print(" %s" % os.path.basename(p["file"]))
    print("=" * 74)
    print(" %s" % p["title"])
    for k in ("Operating conditions", "Wireload mode", "Interconnect mode",
              "Area mode", "Group"):
        if k in h:
            print("   %-22s %s" % (k, h[k]))
    if not rows:
        print("\n  NO PATH TABLE FOUND.  If this file says 'NOT PRODUCED' at the")
        print("  top, the report did not run -- see asic/scripts/report_all.tcl.")
        return None
    if p.get("clock_rows"):
        print("   %-22s %d tables in path 1; using the one that ends at the"
              % ("report layout", p.get("sections", 0)))
        print("   %-22s endpoint (%d rows).  %d clock-path rows set aside."
              % ("", len(rows), len(p["clock_rows"])))

    #  ---- the budget ---------------------------------------------------------
    print("\n THE PERIOD, ACCOUNTED FOR  (ps)")
    for k in ("Clock Edge", "Src Latency", "Net Latency", "Arrival", "Setup",
              "Uncertainty", "Required Time", "Launch Clock", "Data Path",
              "Slack"):
        if k in h and isinstance(h[k], float):
            print("   %-22s %10.0f" % (k, h[k]))

    dp = h.get("Data Path")
    #  ---- logic vs wire ------------------------------------------------------
    #  Genus folds net delay into the driving cell's arc, so a separate "wire"
    #  column does not exist.  What DOES separate the two diagnoses is the
    #  LOAD column: the same cell driving 0.2 fF and driving 4.6 fF is the
    #  same logic and a different delay.  Report both, and let the comparison
    #  between two runs do the rest.
    cellsum = defaultdict(float)
    cellcnt = defaultdict(int)
    for r in rows:
        if r["cell"] in ("(arrival)", "-"):
            continue
        cellsum[r["cell"]] += r["delay"]
        cellcnt[r["cell"]] += 1
    total = sum(cellsum.values())
    levels = sum(cellcnt.values())
    loads = [r["load"] for r in rows if r["load"] > 0]
    trans = [r["trans"] for r in rows if r["trans"] > 0]

    print("\n THE PATH")
    print("   levels of logic        %10d" % levels)
    print("   sum of cell arcs       %10.0f ps" % total)
    if dp:
        print("   data path (report)     %10.0f ps" % dp)
    print("   mean delay per level   %10.1f ps" % (total / levels if levels else 0))
    if loads:
        print("   load   min/mean/max    %6.1f /%6.1f /%6.1f fF"
              % (min(loads), sum(loads) / len(loads), max(loads)))
    if trans:
        print("   trans  min/mean/max    %6.0f /%6.0f /%6.0f ps"
              % (min(trans), sum(trans) / len(trans), max(trans)))

    #  ---- cell vs wire -------------------------------------------------------
    #  A -split_delay report emits the LOAD (net) delay as its own row.  Those
    #  rows do not carry a library cell name, so classify by whether the cell
    #  field looks like one.  This is the split that decides the next week:
    #  wire-dominated is a floorplan problem, cell-dominated is a pipelining
    #  problem, and you cannot tell them apart from WNS alone.
    def is_libcell(c):
        return bool(re.match(r"^[A-Z][A-Z0-9_]*$", c))
    wire = sum(r["delay"] for r in rows if not is_libcell(r["cell"])
               and r["cell"] not in ("(arrival)",))
    cell = sum(r["delay"] for r in rows if is_libcell(r["cell"]))
    if wire > 0:
        tot = wire + cell
        print("\n CELL vs WIRE  (from -split_delay rows)")
        print("   cell delay             %10.0f ps  %5.1f%%" % (cell, 100.0*cell/tot))
        print("   wire delay             %10.0f ps  %5.1f%%" % (wire, 100.0*wire/tot))
        if wire > cell:
            print("   -> WIRE-DOMINATED.  A floorplan is the lever; re-synthesising")
            print("      the same netlist onto the same unplaced die will not help.")
        else:
            print("   -> CELL-DOMINATED.  Retiming or an RTL pipeline stage is the")
            print("      lever.  A floorplan alone will not close this.")
    elif dp and total and dp - total > 0.15 * dp:
        print("\n CELL vs WIRE")
        print("   cell arcs sum to %.0f ps but the report's data path is %.0f ps."
              % (total, dp))
        print("   The missing %.0f ps (%.0f%%) is net delay folded into rows this"
              % (dp - total, 100.0 * (dp - total) / dp))
        print("   report does not itemise.  Re-run with -split_delay to see it:")
        print("     report_timing -max_paths 5 -nworst 1 -path_type full \\")
        print("                   -split_delay -nets > datapath.rpt")

    print("\n WHERE THE DELAY IS, BY CELL TYPE")
    for c, d in sorted(cellsum.items(), key=lambda kv: -kv[1])[:12]:
        print("   %-14s %3d x  %7.0f ps  %5.1f%%"
              % (c, cellcnt[c], d, 100.0 * d / total if total else 0))

    print("\n THE TEN SLOWEST ARCS")
    for r in sorted(rows, key=lambda r: -r["delay"])[:10]:
        pin = r["pin"]
        if len(pin) > 58:
            pin = "..." + pin[-55:]
        print("   %6.0f ps  %-11s load %5.1f fF  %s"
              % (r["delay"], r["cell"], r["load"], pin))

    #  ---- adder-tree share ---------------------------------------------------
    #  The CMULT3 CSA tree is the suspect.  Name it explicitly rather than
    #  making you eyeball 25 instance paths.
    csa = [r for r in rows if "csa_tree" in r["pin"] or "cdnfadd" in r["pin"]]
    if csa:
        s = sum(r["delay"] for r in csa)
        print("\n CARRY-SAVE ADDER TREE (csa_tree_* / cdnfadd_*)")
        print("   %d of %d levels, %.0f ps = %.0f%% of the cell delay"
              % (len(csa), levels, s, 100.0 * s / total if total else 0))
        print("   This is the multiplier.  If it dominates, the fix is a")
        print("   pipeline register inside CMULT3, not a synthesis option.")
    return {"total": total, "levels": levels, "dp": dp,
            "slack": h.get("Slack"), "cellsum": cellsum,
            "maxload": max(loads) if loads else 0}


def main(argv):
    if len(argv) < 2:
        print("usage: path_anatomy.py <timing.rpt> [<timing.rpt to compare>]")
        return 2
    res = []
    for raw in argv[1:]:
        #  STRIP THE ARGUMENT.  A multi-line command pasted onto ONE line turns
        #  every "\<newline>" continuation into "\ " -- an ESCAPED SPACE -- so
        #  the shell hands us a filename with a leading space and the error
        #  reads "no such file:  asic/..." with two spaces after the colon.
        #  That is a paste artefact, not a missing file, so fix it rather than
        #  making the user spot it.
        f = raw.strip()
        if f != raw:
            print("  (stripped whitespace from the argument -- if you pasted a")
            print("   multi-line command onto one line, the '\\' continuations")
            print("   became escaped spaces.  Harmless; using '%s'.)" % f)
        if not os.path.exists(f):
            print("  no such file: %s" % f)
            d = os.path.dirname(f) or "."
            if os.path.isdir(d):
                have = sorted(x for x in os.listdir(d) if x.endswith(".rpt"))
                if have:
                    print("  %s contains:" % d)
                    for x in have:
                        n = os.path.getsize(os.path.join(d, x))
                        flag = "   <-- EMPTY" if n == 0 else ""
                        print("     %8d  %s%s" % (n, x, flag))
                else:
                    print("  %s has no .rpt files in it." % d)
            else:
                print("  %s is not a directory either." % d)
            return 1
        res.append((f, report(parse(f))))
        print()
    if len(res) == 2 and res[0][1] and res[1][1]:
        a, b = res[0][1], res[1][1]
        print("=" * 74)
        print(" COMPARISON   %s  ->  %s"
              % (os.path.basename(res[0][0]), os.path.basename(res[1][0])))
        print("=" * 74)
        for k, lab, u in (("levels", "levels of logic", ""),
                          ("total", "sum of cell arcs", " ps"),
                          ("dp", "data path", " ps"),
                          ("slack", "slack", " ps"),
                          ("maxload", "worst load", " fF")):
            x, y = a.get(k), b.get(k)
            if x is None or y is None:
                continue
            print("   %-20s %10.0f%s  ->%10.0f%s   (%+.0f)"
                  % (lab, x, u, y, u, y - x))
        print()
        print("   READ IT LIKE THIS:")
        print("     levels and cell-arc sum roughly UNCHANGED, data path much")
        print("     longer  -> the extra delay is LOAD/WIRE.  A floorplan fixes")
        print("     it; re-synthesising does not.")
        print("     levels or cell-arc sum much LARGER  -> the tool picked a")
        print("     different, slower structure.  That is a synthesis-option")
        print("     or an RTL-pipelining problem.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
