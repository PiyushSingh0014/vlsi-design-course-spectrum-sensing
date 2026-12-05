#!/usr/bin/env python3
"""
diff_trace.py -- find the FIRST cycle on which the gate run stops agreeing
                 with the RTL run.

    python3 asic/scripts/diff_trace.py asic/sim/porttrace_rtl.txt \
                                       asic/sim/porttrace_gate.txt

The trace files are change-driven: a line appears only when one of the traced
pins moves.  A plain `diff` is therefore misleading -- two runs can write
their lines at different cycles and still hold the same value in between.  So
this reconstructs the full per-cycle state of every pin from each file (each
line holds until the next one) and compares those, which is the comparison
that actually means something.

It reports, per pin, the first cycle on which the two runs disagree.  The
EARLIEST of those is the divergence point: everything before it is proven
identical, everything after it is consequence, and that one pin is where to
look.
"""
import sys, os

# so that piping into `head` ends quietly instead of with a traceback
try:
    from signal import signal, SIGPIPE, SIG_DFL
    signal(SIGPIPE, SIG_DFL)
except Exception:
    pass

ORDER = ["init", "fe", "pa", "cv", "ag", "pu", "fd", "es", "wb", "phi", "psd"]

LONG = {
    "init": "init_done            memories cleared, start accepted",
    "fe":   "front_en_1/2         coset gating -- ADC blanking (Novelty 2)",
    "pa":   "p_active_1/2         active cosets found",
    "cv":   "coop_valid           a fused detection is on the bus",
    "ag":   "coop_agree           both nodes saw this one",
    "pu":   "coop_pu_present      any PU present",
    "fd":   "fusion_done          sensing period finished",
    "es":   "coop_early_stop      TH_STOP fired",
    "wb":   "coop_wb              wideband bin of the detection",
    "phi":  "coop_freq            normalised frequency of the detection",
    "psd":  "coop_psd             fused PSD of the detection",
}


def load(path):
    if not os.path.exists(path):
        print("ERROR: %s not found." % path)
        return None
    ev = []
    for ln in open(path, errors="replace"):
        ln = ln.strip()
        if not ln.startswith("c="):
            continue
        st, cyc = {}, None
        for tok in ln.split():
            if "=" not in tok:
                continue
            k, v = tok.split("=", 1)
            if k == "c":
                cyc = int(v)
            else:
                st[k] = v
        if cyc is not None:
            ev.append((cyc, st))
    ev.sort(key=lambda e: e[0])
    return ev


def state_at(ev, cyc):
    """last event at or before cyc"""
    lo, hi, best = 0, len(ev) - 1, None
    while lo <= hi:
        mid = (lo + hi) // 2
        if ev[mid][0] <= cyc:
            best = ev[mid][1]
            lo = mid + 1
        else:
            hi = mid - 1
    return best


def main(a_path, b_path):
    A, B = load(a_path), load(b_path)
    if A is None or B is None:
        return 1
    if not A or not B:
        print("ERROR: one of the traces has no c= lines.")
        print("  %-40s %d events" % (a_path, len(A)))
        print("  %-40s %d events" % (b_path, len(B)))
        print("  Was +define+PORTTRACE actually passed, and was xrun started")
        print("  from the repo root?")
        return 1

    print("=" * 74)
    print(" A = %s   %d events, last cycle %d" % (a_path, len(A), A[-1][0]))
    print(" B = %s   %d events, last cycle %d" % (b_path, len(B), B[-1][0]))
    print("=" * 74)

    cycles = sorted(set([c for c, _ in A] + [c for c, _ in B]))
    limit = min(A[-1][0], B[-1][0])
    firsts = {}
    for c in cycles:
        if c > limit:
            break
        sa, sb = state_at(A, c), state_at(B, c)
        if sa is None or sb is None:
            continue
        for k in ORDER:
            if k in firsts:
                continue
            if k in sa and k in sb and sa[k] != sb[k]:
                firsts[k] = (c, sa[k], sb[k])

    if not firsts:
        print()
        print("  NO PIN EVER DISAGREES up to cycle %d." % limit)
        print("  The two runs are identical at the chip boundary.  Whatever")
        print("  differs is not observable on a pin, which means the netlist")
        print("  is functionally correct and the failure is in the comparison,")
        print("  not the design.")
        return 0

    print()
    print(" FIRST DISAGREEMENT, PER PIN")
    print("-" * 74)
    for k in ORDER:
        if k in firsts:
            c, va, vb = firsts[k]
            print("  cycle %-8d %-12s A=%-10s B=%-10s" % (c, k, va, vb))
    print()

    kmin = min(firsts, key=lambda k: firsts[k][0])
    cmin = firsts[kmin][0]
    print("=" * 74)
    print(" DIVERGENCE POINT:  cycle %d, on %s" % (cmin, kmin))
    print("   %s" % LONG.get(kmin, ""))
    print("=" * 74)
    print(" Everything before cycle %d is proven identical at the pins." % cmin)
    print(" Everything after it is consequence.  Look at what feeds %s." % kmin)
    print()

    for name, ev in ((a_path, A), (b_path, B)):
        print("-" * 74)
        print(" %s  -- events around cycle %d" % (name, cmin))
        print("-" * 74)
        idx = [i for i, (c, _) in enumerate(ev) if c <= cmin]
        i = idx[-1] if idx else 0
        for j in range(max(0, i - 4), min(len(ev), i + 5)):
            c, st = ev[j]
            mark = "  <<<" if c == cmin else ""
            print("  c=%-8d %s%s" % (c, " ".join("%s=%s" % (k, st[k])
                                                 for k in ORDER if k in st), mark))
        print()
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2]))
