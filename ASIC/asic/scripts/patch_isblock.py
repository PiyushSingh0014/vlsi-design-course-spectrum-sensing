#!/usr/bin/env python3
"""
patch_isblock.py -- replace EVERY 'is_block' macro query under asic/ with
                    fp_macro_insts, in every .tcl file, not just one.

    python3 asic/scripts/patch_isblock.py            # patch + audit
    python3 asic/scripts/patch_isblock.py --revert

WHY THIS SUPERSEDES patch_macro_place.py.  That one fixed the query in
asic/pnr/macro_place.tcl and stopped there.  The same query also sits in
asic/pnr/run_innovus.tcl line 198, in the macro-halo loop, which is reached
AFTER the floorplan -- so the run got four minutes further and died on the
identical error.  Fixing one occurrence of a copied line is not fixing the
line.  This walks every .tcl under asic/ and fixes all of them.

It also makes sure fp_compat.tcl is sourced by each file that needs it.
That matters now for a reason it did not before: asic/pnr/out/<design>.fp
EXISTS after the last run, so run_innovus.tcl will take the "read the saved
floorplan" branch and never source macro_place.tcl -- which is where
fp_compat.tcl used to be pulled in from.

Idempotent.  Each edited file is backed up once as <file>.preisb, and
--revert restores every one of them.
"""
import os, re, shutil, sys

try:
    from signal import signal, SIGPIPE, SIG_DFL
    signal(SIGPIPE, SIG_DFL)
except Exception:
    pass

ROOT   = "asic"
COMPAT = "asic/pnr/fp_compat.tcl"
SRC    = "source asic/pnr/fp_compat.tcl"
SUFFIX = ".preisb"

PAT = re.compile(
    r"get_db\s+insts\s+-if\s*\{\s*\.base_cell\.is_block\s*==\s*true\s*\}")

HEAD = ("#  --- added by asic/scripts/patch_isblock.py -------------------------------\n"
        "#  'is_block' is not a base_cell attribute in Innovus 21.15 (IMPDBTCL-248).\n"
        "#  fp_macro_insts tries base_class == block first, then three fallbacks.\n"
        "#  Sourcing twice is harmless: redefining a Tcl proc is not an error.\n"
        + SRC + "\n"
        "#  --------------------------------------------------------------------------\n")

# things that could be the NEXT release-sensitive line
SUSPECT = re.compile(r"\b(get_db|set_db|create_place_halo|create_route_halo|"
                     r"place_inst|create_place_blockage|create_route_blockage|"
                     r"add_ring\w*|add_stripe\w*|route_special|create_floorplan|"
                     r"set_interactive_constraint_modes|add_well_taps|add_tie_cells|"
                     r"add_fillers|add_diodes|create_clock_tree_spec)\b")


def tcl_files():
    out = []
    for dirpath, _, names in os.walk(ROOT):
        for n in sorted(names):
            if n.endswith(".tcl"):
                p = os.path.join(dirpath, n)
                if os.path.abspath(p) != os.path.abspath(COMPAT):
                    out.append(p)
    return out


def revert():
    n = 0
    for f in tcl_files():
        bak = f + SUFFIX
        if os.path.exists(bak):
            shutil.copy2(bak, f)
            print("restored %s" % f)
            n += 1
    print("reverted %d file(s)." % n)
    return 0 if n else 1


def audit(paths):
    print("")
    print("=" * 72)
    print(" AUDIT -- release-sensitive lines still in the P&R scripts.")
    print(" If Innovus stops again, paste this with the new error.")
    print("=" * 72)
    total = 0
    for p in paths:
        rows = []
        for i, ln in enumerate(open(p, errors="replace"), 1):
            s = ln.rstrip("\n")
            if s.lstrip().startswith("#"):
                continue
            if SUSPECT.search(s):
                rows.append((i, s.strip()[:104]))
        if rows:
            print("")
            print("  %s" % p)
            for i, s in rows:
                print("    %4d  %s" % (i, s))
            total += len(rows)
    print("")
    print("  %d line(s) total" % total)
    print("=" * 72)


def main():
    if "--revert" in sys.argv:
        return revert()
    if not os.path.isdir(ROOT):
        print("ERROR: no asic/ directory -- run this from the REPO ROOT.")
        return 1
    if not os.path.exists(COMPAT):
        print("ERROR: %s not found.  Extract the floorplan-fix package first."
              % COMPAT)
        return 1

    files = tcl_files()
    touched, already = [], []

    for f in files:
        try:
            src = open(f, errors="replace").read()
        except Exception as e:
            print("  skip %s (%s)" % (f, e))
            continue

        hits = len(PAT.findall(src))
        needs_src = (hits > 0 or "fp_macro_insts" in src) and SRC not in src

        if hits == 0 and not needs_src:
            if "fp_macro_insts" in src:
                already.append(f)
            continue

        bak = f + SUFFIX
        if not os.path.exists(bak):
            shutil.copy2(f, bak)

        if hits:
            src = PAT.sub("fp_macro_insts", src)
        if SRC not in src:
            src = HEAD + src

        open(f, "w").write(src)
        touched.append((f, hits))

    if not touched and not already:
        print("no 'is_block' query found anywhere under asic/ -- nothing to do.")
        audit([p for p in files if "pnr" in p])
        return 0

    for f, hits in touched:
        print("patched %-40s  %d query/queries rewritten" % (f, hits))
    for f in already:
        print("already patched %s" % f)

    left = []
    for f in files:
        s = open(f, errors="replace").read()
        for i, ln in enumerate(s.split("\n"), 1):
            if "is_block" in ln and not ln.lstrip().startswith("#"):
                left.append((f, i, ln.strip()[:80]))
    if left:
        print("")
        print("  !! 'is_block' still appears outside a comment:")
        for f, i, s in left:
            print("     %s:%d  %s" % (f, i, s))

    audit([p for p in files if os.path.dirname(p).endswith("pnr")])
    print("")
    print("revert with:  python3 asic/scripts/patch_isblock.py --revert")
    return 0


if __name__ == "__main__":
    sys.exit(main())
