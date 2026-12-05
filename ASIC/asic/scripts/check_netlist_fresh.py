#!/usr/bin/env python3
# ===========================================================================
#  check_netlist_fresh.py -- REFUSE to simulate a netlist that is older than
#  the RTL it was supposed to be built from.
#
#  WHY THIS EXISTS.
#
#  On 2026-09-12 12:57 Genus wrote asic/syn/out/cwss_m2_asic_top_syn.v.  Its
#  own log records that it read
#          ./rtl/cordic_rotation.v
#          ./rtl/cordic_vectoring_two.v
#  and reported VLOGPT-37 on the `initial begin : POWER_UP` block in each, so
#  valid_pipe[1..ITER] went into that netlist with no reset and no power-up
#  value -- i.e. X at time 0, straight into
#          pu_valid_out <= valid_d1 && above_cfar && above_floor
#
#  The fix for exactly that -- asic/patches/cordic_rotation.v and
#  asic/patches/cordic_vectoring_two.v -- was written on 2026-09-13 at 11:00
#  and 10:58, i.e. TWENTY-TWO HOURS AFTER the netlist.  It was added to
#  run_genus.tcl and to asic/sim/rtl.f, and then:
#
#    * `run_sim.sh rtl`      recompiled -> used the patch     -> 5 of 5
#    * `run_sim.sh rtlmacro` recompiled -> used the patch     -> 5 of 5
#    * `run_sim.sh syn`      reused the old netlist           -> 0 of 5
#    * Conformal LEC         golden = patched RTL,
#                            revised = pre-patch netlist      -> 2,100 DFF
#                                                               "non-equivalent"
#
#  Every one of those results is what you would predict, and together they
#  read exactly like "synthesis corrupts the CORDIC datapath".  They do not
#  mean that.  They mean the netlist was never rebuilt.  Three debugging
#  cycles went into chasing a synthesis bug that does not exist.
#
#  A netlist is a BUILD PRODUCT.  Nothing in this flow made it act like one,
#  so this script does: it refuses to run if the netlist is older than any
#  source it should contain, or if Genus never read a file the current
#  run_genus.tcl says it must.
#
#  Usage:   python3 asic/scripts/check_netlist_fresh.py [syn|pnr]
#  Exit 0 = fresh.  Exit 1 = stale, with the offending files named.
# ===========================================================================
import os, re, sys, glob, time

ROOT = os.getcwd()
MODE = (sys.argv[1] if len(sys.argv) > 1 else "syn").lower()


def die(msg):
    print(msg)
    sys.exit(1)


def tcl_braced_list(text, varname):
    """Pull `set <varname> { ... }` out of a Tcl script as a list of words."""
    m = re.search(r"^\s*set\s+" + re.escape(varname) + r"\s*\{(.*?)\}",
                  text, re.S | re.M)
    if not m:
        die("FATAL: could not find `set %s { ... }` in run_genus.tcl" % varname)
    body = re.sub(r"#[^\n]*", "", m.group(1))          # strip Tcl comments
    return [w for w in body.split() if w]


# ---------------------------------------------------------------------------
# 1.  What SHOULD be in the netlist, according to run_genus.tcl itself.
#     Derived from the script, never duplicated here, so the two cannot drift.
# ---------------------------------------------------------------------------
GENUS_TCL = os.path.join(ROOT, "asic/syn/run_genus.tcl")
if not os.path.isfile(GENUS_TCL):
    die("FATAL: asic/syn/run_genus.tcl not found -- run from the repo root.")
tcl = open(GENUS_TCL).read()

asic_files = tcl_braced_list(tcl, "ASIC_FILES")
shadowed = set(tcl_braced_list(tcl, "SHADOWED"))
core_files = [f for f in sorted(glob.glob("rtl/*.v"))
              if os.path.basename(f) not in shadowed]
expected = asic_files + core_files

missing_on_disk = [f for f in expected if not os.path.isfile(f)]
if missing_on_disk:
    die("FATAL: run_genus.tcl lists files that do not exist:\n    " +
        "\n    ".join(missing_on_disk))


# ---------------------------------------------------------------------------
# 2.  Which netlist is actually about to be simulated.  Read it out of the
#     .f file rather than assuming, so renaming the output cannot fool this.
# ---------------------------------------------------------------------------
FLIST = "asic/sim/%s.f" % MODE
if not os.path.isfile(FLIST):
    die("FATAL: %s not found." % FLIST)

netlist = None
for line in open(FLIST):
    line = line.split("//")[0].strip()
    if line.endswith(".v") and not line.startswith("-") and "/out/" in line:
        netlist = line
        break
if netlist is None:
    die("FATAL: no netlist path found in %s." % FLIST)
#  An override, for deliberately checking an archived netlist:
#      python3 asic/scripts/check_netlist_fresh.py syn --netlist <path>
if "--netlist" in sys.argv:
    netlist = sys.argv[sys.argv.index("--netlist") + 1]

if not os.path.isfile(netlist):
    #  run_genus.tcl archives asic/syn/out to asic/syn/out_<stamp> when it
    #  starts a new run.  Say so rather than just "missing" -- an empty out/
    #  beside a full out_<stamp>/ means the last synthesis ABORTED, and the
    #  netlist you were simulating is the archived one.
    base = os.path.basename(netlist)
    archived = sorted(glob.glob(os.path.join(
        os.path.dirname(os.path.dirname(netlist)), "out_*", base)))
    hint = ""
    if archived:
        hint = ("\n\n       Archived netlists that DO exist:\n         " +
                "\n         ".join(
                    "%s   (built %s)" % (a, time.strftime(
                        "%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(a))))
                    for a in archived) +
                "\n\n       An empty out/ beside a full out_<stamp>/ means the last\n"
                "       synthesis run ABORTED.  Re-synthesise; do not point syn.f\n"
                "       at the archive, which is what produced the stale-netlist\n"
                "       results this script exists to catch.")
    die("FATAL: %s names a netlist that does not exist:\n    %s%s"
        % (FLIST, netlist, hint))

nl_mtime = os.path.getmtime(netlist)
nl_when = time.strftime("%Y-%m-%d %H:%M", time.localtime(nl_mtime))


# ---------------------------------------------------------------------------
# 3.  What Genus ACTUALLY read.  Prefer the manifest run_genus.tcl writes next
#     to the netlist; fall back to parsing the log for netlists built before
#     the manifest existed.
# ---------------------------------------------------------------------------
manifest = os.path.join(os.path.dirname(netlist), "srcs.manifest")
read_files, provenance = None, None

if os.path.isfile(manifest) and os.path.getmtime(manifest) >= nl_mtime - 300:
    read_files = [l.strip() for l in open(manifest)
                  if l.strip() and not l.startswith("#")]
    provenance = "manifest (%s)" % manifest
else:
    best, best_gap = None, None
    for log in glob.glob("asic/syn/log/*"):
        if os.path.isdir(log):
            continue
        try:
            txt = open(log, errors="ignore").read()
        except OSError:
            continue
        if "Reading Verilog file" not in txt:
            continue
        gap = abs(os.path.getmtime(log) - nl_mtime)
        if best_gap is None or gap < best_gap:
            best, best_gap, best_txt = log, gap, txt
    if best is None:
        die("FATAL: no manifest beside the netlist and no Genus log that\n"
            "       records a file list.  Cannot establish what went into\n"
            "       %s -- re-synthesise." % netlist)
    read_files = re.findall(r"Reading Verilog file '([^']*)'", best_txt)
    provenance = "Genus log %s" % best

read_norm = set()
for f in read_files:
    f = f.strip()
    if f.startswith("./"):
        f = f[2:]
    read_norm.add(f)


# ---------------------------------------------------------------------------
# 4.  The three checks.
# ---------------------------------------------------------------------------
problems = []

#  A. a file the current flow says must be compiled, that Genus never read.
#     This is the cordic_rotation case: the patch existed, the netlist did
#     not contain it, and nothing said so.
not_read = [f for f in expected if f not in read_norm]

#  B. a shadowed file that got in anyway -- the same bug from the other side.
leaked = sorted(f for f in read_norm
                if os.path.basename(f) in shadowed and f.startswith("rtl/"))

#  C. plain staleness: a source edited after the netlist was written.
newer = []
for f in expected:
    mt = os.path.getmtime(f)
    if mt > nl_mtime + 1:
        newer.append((f, time.strftime("%Y-%m-%d %H:%M", time.localtime(mt))))

if not_read:
    problems.append(
        "  (A) %d source file(s) the current run_genus.tcl requires were NOT\n"
        "      compiled into this netlist:\n        %s"
        % (len(not_read), "\n        ".join(not_read)))
if leaked:
    problems.append(
        "  (B) %d file(s) listed in SHADOWED were compiled from rtl/ anyway,\n"
        "      so the ASIC patch was bypassed:\n        %s"
        % (len(leaked), "\n        ".join(leaked)))
if newer:
    problems.append(
        "  (C) %d source file(s) are NEWER than the netlist:\n        %s"
        % (len(newer), "\n        ".join("%s   (%s)" % (f, w) for f, w in newer)))


# ---------------------------------------------------------------------------
# 5.  Verdict.
# ---------------------------------------------------------------------------
print("  netlist   : %s   (built %s)" % (netlist, nl_when))
print("  provenance: %s" % provenance)
print("  expected  : %d files (%d ASIC + %d core)"
      % (len(expected), len(asic_files), len(core_files)))

if not problems:
    print("  NETLIST IS FRESH -- every required source is in it, none is newer.")
    sys.exit(0)

print("")
print("  " + "=" * 68)
print("  NETLIST IS STALE.  Simulating it will not test your RTL.")
print("  " + "=" * 68)
for p in problems:
    print(p)
print("")
print("  Re-synthesise before simulating:")
print("      setenv RETIME 0            # csh/tcsh")
print("      setenv SUPER_THREAD 1")
print("      genus -f asic/syn/run_genus.tcl -log asic/syn/log/genus_fresh")
print("")
print("  (To simulate the old netlist anyway -- which only ever makes sense")
print("   when you are deliberately reproducing an old result -- set")
print("   HEMCWSS_ALLOW_STALE=1.)")
sys.exit(1)
