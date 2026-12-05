#!/usr/bin/env python3
"""
check_asic_rtl.py -- offline checks on the ASIC RTL layer.

There is no Verilog compiler in this environment, so this does the three things
that CAN be done without one and that catch the mistakes that actually happen
when porting an FPGA design:

  1. structural balance -- module/endmodule, begin/end, generate/endgenerate,
     case/endcase, function/endfunction, and bracket nesting;
  2. INSTANCE-vs-MODULE port and parameter cross-check -- every port named in
     an instantiation must exist on the module being instantiated, and every
     port of that module must be connected.  A silently unconnected input is
     the classic port-order-changed bug and it synthesises to a tied-off net;
  3. ASIC hygiene -- no vendor primitives, no `initial` initialising an array,
     no $readmemh, in any file that will be read by Genus.

This is NOT a substitute for `xrun -compile`.  Run that first, on real tools.
Exit 0 = all good.
"""
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ASIC = os.path.dirname(HERE)
ROOT = os.path.dirname(ASIC)

# --------------------------------------------------------------- gather files
ASIC_RTL = os.path.join(ASIC, "rtl")
PATCHED  = os.path.join(ASIC, "patches")
CORE_RTL = os.path.join(ROOT, "rtl")

def vfiles(d):
    return sorted(f for f in os.listdir(d) if f.endswith(".v")) if os.path.isdir(d) else []

MOD_RE  = re.compile(r"\bmodule\s+(\w+)\s*(#\s*\((.*?)\))?\s*\((.*?)\)\s*;", re.S)
def module_ports(src):
    """{name: (ports set, params set)} for every module in src"""
    out = {}
    s = strip(src)
    for m in MOD_RE.finditer(s):
        name, _, pblk, portblk = m.groups()
        ports = set(re.findall(r"\b(\w+)\s*(?:,|$)", portblk)) if portblk else set()
        # ANSI style: last identifier of each comma-separated chunk
        ports = set()
        for chunk in portblk.split(","):
            ids = re.findall(r"\b[A-Za-z_]\w*\b", chunk)
            if ids: ports.add(ids[-1])
        params = set()
        if pblk:
            for chunk in re.split(r",(?![^\[]*\])", pblk):
                mm = re.match(r"\s*parameter\s+(?:integer\s+|signed\s+|\[[^\]]*\]\s*)?(\w+)", chunk)
                if mm: params.add(mm.group(1))
                else:
                    ids = re.findall(r"\b([A-Za-z_]\w*)\s*=", chunk)
                    if ids: params.add(ids[0])
        out[name] = (ports, params)
    return out


fails = []
def ck(cond, msg):
    print(("   ok   " if cond else "  FAIL  ") + msg)
    if not cond: fails.append(msg)

def strip(src):
    """remove comments and strings so keyword counting is honest"""
    src = re.sub(r"/\*.*?\*/", " ", src, flags=re.S)
    src = re.sub(r"//[^\n]*", " ", src)
    src = re.sub(r'"[^"\n]*"', ' "" ', src)
    return src

KW = [("module", "endmodule"), ("generate", "endgenerate"),
      ("case", "endcase"), ("function", "endfunction"), ("begin", "end")]

def balance(src):
    s = strip(src)
    out = {}
    toks = re.findall(r"\b\w+\b", s)
    # casex/casez close with endcase too; `end` also ends begin
    n_case = sum(1 for t in toks if t in ("case", "casex", "casez"))
    counts = {t: toks.count(t) for t in
              ("module","endmodule","generate","endgenerate","endcase",
               "function","endfunction","begin","end")}
    counts["case"] = n_case
    # `end` counts include endmodule/endcase/... only as separate tokens, fine
    out["module"]   = counts["module"]   - counts["endmodule"]
    out["generate"] = counts["generate"] - counts["endgenerate"]
    out["case"]     = counts["case"]     - counts["endcase"]
    out["function"] = counts["function"] - counts["endfunction"]
    out["begin"]    = counts["begin"]    - counts["end"]
    for a, b in (("(", ")"), ("[", "]"), ("{", "}")):
        out[a] = s.count(a) - s.count(b)
    return out

# ------------------------------------------------------- 0. tree layout
#  asic/ is an OVERLAY, not a replacement.  The 29 unchanged core modules are
#  read straight out of rtl/; only the 7 new or edited ones live under asic/.
#  Get the layout wrong and Genus either cannot find bf2i.v at all, or -- worse
#  -- finds TWO copies of a shadowed module and picks one at random.
SHADOW = ["xilinx_simple_dual_port_2_clock_ram.v", "von_mises_rom.v",
          "vector_accumulator.v", "phase_diff_engine.v", "psd_accumulator.v",
          "cordic.v", "cordic_vectoring.v", "twiddle_rom.v"]
DROP   = ["adc_replay.v"]
NEEDED = ["bf2i.v", "bf2ii.v", "cordic.v", "cwss_m2_system_top.v",
          "cwss_node_top.v", "r22sdf_8192pt.v", "psd_accumulator.v",
          "phase_zone_ladder.v", "crt_disambiguation_unit.v"]

print("\n0. tree layout  (asic/ must sit BESIDE rtl/, not replace it)")
ck(os.path.isdir(CORE_RTL), "rtl/ exists at %s" % CORE_RTL)
if os.path.isdir(CORE_RTL):
    core = set(vfiles(CORE_RTL))
    missing = [f for f in NEEDED if f not in core]
    ck(not missing, "core design files present in rtl/ (%d .v)%s"
       % (len(core), "" if not missing else "  <-- MISSING %s" % missing))
    for f in SHADOW:
        ck(f in core, "rtl/%s still present (shadowed, not deleted)" % f)
    if DROP[0] in core:
        print("   --   rtl/%s present and correctly NOT read (FPGA-only)" % DROP[0])
    keep = sorted(f for f in core if f not in SHADOW and f not in DROP)
    n_ar = len(vfiles(ASIC_RTL)) if os.path.isdir(ASIC_RTL) else 0
    n_pa = len(vfiles(PATCHED)) if os.path.isdir(PATCHED) else 0
    print("   --   ASIC build reads %d from rtl/ + %d from asic/rtl + %d from "
          "asic/patches = %d" % (len(keep), n_ar, n_pa, len(keep) + n_ar + n_pa))


# ------------------------------------------- 0b. the compiled file list itself
#  THE CHECK THAT WOULD HAVE SAVED A DAY.  asic/sim/rtl.f is the authoritative
#  list of what gets compiled.  Resolve it and make sure no module is defined
#  twice: Xcelium does not stop on a duplicate module, it takes one of them and
#  carries on, so "which vector_accumulator did I actually simulate" becomes a
#  coin flip you cannot see in the log.
print("\n0b. the file list in asic/sim/rtl.f")
FL = os.path.join(ASIC, "sim", "rtl.f")
if not os.path.exists(FL):
    ck(False, "asic/sim/rtl.f missing")
else:
    listed, missing_f = [], []
    for line in open(FL, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("//") or line.startswith("-"):
            continue
        listed.append(line)
        if not os.path.exists(os.path.join(ROOT, line)):
            missing_f.append(line)
    ck(not missing_f, "every file in rtl.f exists (%d listed)%s"
       % (len(listed), "" if not missing_f else "  <-- MISSING %s" % missing_f))

    seen = {}
    dup = []
    for rel in listed:
        fp = os.path.join(ROOT, rel)
        if not os.path.exists(fp):
            continue
        for mod in module_ports(open(fp, encoding="utf-8", errors="replace").read()):
            if mod in seen:
                dup.append("%s  defined in BOTH %s and %s" % (mod, seen[mod], rel))
            else:
                seen[mod] = rel
    ck(not dup, "no module compiled twice (%d modules)%s"
       % (len(seen), "" if not dup else "\n            " + "\n            ".join(dup)))

    #  adc_replay is expected in the SIM list and must never be in the Genus one.
    ck(any(l.endswith("adc_replay.v") for l in listed),
       "adc_replay.v is in rtl.f -- it is the testbench's ADC model")
    gf = os.path.join(ASIC, "syn", "run_genus.tcl")
    if os.path.exists(gf):
        g = open(gf, encoding="utf-8").read()
        ck("adc_replay.v" in g and "SHADOWED" in g,
           "run_genus.tcl excludes adc_replay.v from synthesis")

#  THE OVERLAY IS WHAT rtl.f READS FROM asic/ -- not everything sitting in
#  those directories.  Copying the core RTL into asic/rtl/ is harmless (it is
#  not compiled) but it used to make sections 1-3 audit 37 files that are not
#  part of the ASIC layer at all, and report their FPGA `initial` blocks as
#  failures of a port that never touched them.  Scope it properly.
OVERLAY = []
CLUTTER = []
if os.path.exists(FL):
    read_from_asic = set()
    for line in open(FL, encoding="utf-8"):
        line = line.strip()
        if line.startswith("asic/") and line.endswith(".v"):
            read_from_asic.add(line)
    for d, tag in ((ASIC_RTL, "asic/rtl"), (PATCHED, "asic/patches")):
        for f in vfiles(d):
            rel = os.path.relpath(os.path.join(d, f), ROOT).replace(os.sep, "/")
            (OVERLAY if rel in read_from_asic else CLUTTER).append((tag, f, os.path.join(d, f)))

print("\n0c. rtlmacro.f compiles the SAME sources as rtl.f")
#
#  asic/rtl/sram_1r1w.v picks its memory implementation from `ifdef SRAM_MACRO,
#  which a parameter override cannot reach.  Genus reads the design WITH that
#  define; rtl.f reads it WITHOUT.  So rtl.f signs off IMPL = "BEHAV" and the
#  netlist is IMPL = "MACRO" -- two different designs.
#
#  rtlmacro.f closes that gap.  It is only worth anything if it is the same
#  design, so: identical source list, identical order, differing ONLY by the
#  define and the macro models.  Any drift and the run stops meaning what it
#  claims to mean, so this fails rather than warns.
RTLMACRO = os.path.join(ASIC, "sim", "rtlmacro.f")

def _srcs(path):
    out = []
    for line in open(path, encoding="utf-8"):
        s = line.strip()
        if not s or s.startswith("//"):        continue
        if s in ("-timescale 1ns/1ps",):       continue
        if s.startswith("-define"):            continue
        if s.startswith("-v "):                continue
        out.append(s)
    return out

if not os.path.exists(RTLMACRO):
    ck(False, "%-38s MISSING -- the macro configuration is never simulated" % "asic/sim/rtlmacro.f")
elif not os.path.exists(FL):
    ck(False, "%-38s missing, cannot compare" % "asic/sim/rtl.f")
else:
    a, b = _srcs(FL), _srcs(RTLMACRO)
    if a == b:
        ck(True, "%-38s same %d sources, same order, as rtl.f" % ("asic/sim/rtlmacro.f", len(a)))
    else:
        only_rtl   = [x for x in a if x not in b]
        only_macro = [x for x in b if x not in a]
        ck(False, "%-38s DRIFTED from rtl.f%s%s" % ("asic/sim/rtlmacro.f",
           ("  missing: %s" % only_rtl[:4]) if only_rtl else "",
           ("  extra: %s" % only_macro[:4]) if only_macro else ""))
    d = open(RTLMACRO, encoding="utf-8").read()
    ck("-define SRAM_MACRO" in d,
       "%-38s carries -define SRAM_MACRO" % "asic/sim/rtlmacro.f")
    ck("sram_macros/verilog/sram_macros.v" in d,
       "%-38s compiles the macro models" % "asic/sim/rtlmacro.f")
    ck("SRAM_MACRO" not in open(FL, encoding="utf-8").read(),
       "%-38s does NOT define SRAM_MACRO (it is the BEHAV reference)" % "asic/sim/rtl.f")

print("\n0d. the LEC dofile compares the SAME golden as rtl.f simulates")
#
#  GLS is zero-delay, so a GLS failure is a logic difference and Conformal is
#  the tool that names it.  That argument only holds if LEC's golden is the
#  design we simulate: same sources, same SRAM_MACRO define.  A LEC run whose
#  golden quietly differs from the simulated RTL produces confident nonsense.
LECDO = os.path.join(ASIC, "signoff", "lec_rtl_vs_syn.do")
if not os.path.exists(LECDO):
    print("   --   asic/signoff/lec_rtl_vs_syn.do  absent (only needed to debug a GLS failure)")
else:
    d = open(LECDO, encoding="utf-8").read()
    sim = [l.strip() for l in open(FL, encoding="utf-8")
           if l.strip().endswith(".v") and not l.strip().startswith("//")
           and "tb_cwss_asic" not in l and "adc_replay" not in l]
    #  The golden source list, wherever the dofile keeps it: a
    #  `set GOLDEN_FILES { ... }` block (tclmode form), else the files inline
    #  between -golden and -revised.  Never the revised read -- that names the
    #  netlist, which is an asic/... .v too and would count as a golden source.
    m = re.search(r"set\s+GOLDEN_FILES\s*\{(.*?)\}", d, re.S)
    g = m.group(1) if m else d.split("-golden", 1)[-1].split("-revised", 1)[0]
    lec = re.findall(r"((?:rtl|asic)/\S+\.v)", g)
    extra = [f for f in lec if f not in sim]
    drop  = [f for f in sim if f not in lec]
    ck(not extra, "%-38s golden is a subset of rtl.f (%d of %d)%s"
       % ("lec_rtl_vs_syn.do", len(lec), len(sim),
          "" if not extra else "  <-- reads what rtl.f does NOT: %s" % extra[:4]))
    if drop:
        print("   --   %-38s not compared (not instantiated): %s"
              % ("lec_rtl_vs_syn.do", ", ".join(os.path.basename(x) for x in drop)))
    ck("SRAM_MACRO" in d,
       "%-38s golden is read with SRAM_MACRO defined" % "lec_rtl_vs_syn.do")
    ck("cwss_m2_asic_top_syn.v" in d,
       "%-38s revised is the synthesised netlist" % "lec_rtl_vs_syn.do")
    ck(not re.search(r"\\\\\s*$", d, re.M),
       "%-38s no doubled line continuations" % "lec_rtl_vs_syn.do")
    #  A template that ate its own braces produced
    #      set GOLDEN_FILES asic/rtl/sram_1r1w.v \\
    #  which Tcl rejects as "wrong # args" -- after the tool had been launched.
    #  Balance is cheap to check here and expensive to discover there.
    ck(d.count("{") == d.count("}"),
       "%-38s braces balanced (%d open, %d close)"
       % ("lec_rtl_vs_syn.do", d.count("{"), d.count("}")))
    #  tclmode MUST be the first line.  Before it Conformal is in native mode,
    #  where `#` is not a comment -- a `#` header above it aborts the run on
    #  line 1, which is exactly how this file failed twice.
    first = next((l.strip() for l in d.splitlines() if l.strip()), "")
    ck(first == "tclmode",
       "%-38s first line is tclmode (found %r)" % ("lec_rtl_vs_syn.do", first[:30]))
    ck("-sv09" in d or "-systemverilog" in d,
       "%-38s golden read is SystemVerilog-capable" % "lec_rtl_vs_syn.do")
    ck("add_notranslate_modules" in d or "black_box" in d,
       "%-38s SRAM macros are black-boxed" % "lec_rtl_vs_syn.do")

print("\n1. structural balance  (the %d overlay files rtl.f actually reads)" % len(OVERLAY))
srcs = {}
for tag, f, fp in OVERLAY:
    srcs[f] = open(fp, encoding="utf-8", errors="replace").read()
    b = balance(srcs[f])
    bad = {k: v for k, v in b.items() if v != 0}
    ck(not bad, "%-14s %-36s %s" % (tag, f, "balanced" if not bad else "UNBALANCED %s" % bad))

if CLUTTER:
    print("\n   %d file(s) in asic/ are NOT in rtl.f and are NOT compiled:" % len(CLUTTER))
    for tag, f, _ in CLUTTER:
        print("   --   %s/%s" % (tag, f))
    print("   They are harmless today -- but asic/ is an OVERLAY, and a stray")
    print("   copy of a core module is one edited file list away from being")
    print("   compiled instead of the real one.  Delete them:")
    print("       cd asic/rtl && rm -f %s" %
          " ".join(f for t, f, _ in CLUTTER if t == "asic/rtl")[:400])

print("\n1b. declare-before-use  (what brace balance cannot see)")
#  Xcelium rejects a signal referenced above its declaration:
#      *E,UNDIDN: 'clr_d': undeclared identifier
#  Brace balance says nothing about it, so a file can look perfectly well
#  formed and still fail to parse.  This is the exact bug that an assertion
#  inserted above the register it reads produced.
DECL_RE = re.compile(
    r"^\s*(?:reg|wire|integer|real|genvar)\b[^;=]*?\b(\w+)\s*(?:=[^;]*)?;", re.M)
for tag, f, fp in OVERLAY:
    body = strip(open(fp, encoding="utf-8", errors="replace").read())
    lines = body.split("\n")
    bad = []
    for m in DECL_RE.finditer(body):
        name = m.group(1)
        if len(name) < 3:
            continue
        decl_line = body[:m.start()].count("\n")
        # first textual use of the identifier as a whole word
        first = None
        for i, l in enumerate(lines):
            if re.search(r"\b%s\b" % re.escape(name), l):
                first = i
                break
        if first is not None and first < decl_line:
            bad.append("%s used at line %d, declared at line %d"
                       % (name, first + 1, decl_line + 1))
    ck(not bad, "%-38s every signal declared before use%s"
       % (f, "" if not bad else "\n            " + "\n            ".join(bad)))

print("\n2. ASIC hygiene (nothing vendor-specific reaches Genus)")
BANNED = [(r"\bIBUFDS\b","IBUFDS"), (r"\bBUFG\b","BUFG"), (r"\bBUFGCE\b","BUFGCE"),
          (r"\bMMCM\w*\b","MMCM"), (r"\bRAMB\d+E\d\b","RAMB primitive"),
          (r"\bDSP48E\d\b","DSP48E"), (r"\bxpm_\w+","XPM")]
for f, s in sorted(srcs.items()):
    body = strip(s)
    hits = [n for pat, n in BANNED if re.search(pat, body)]
    ck(not hits, "%-38s no vendor primitives%s" % (f, "" if not hits else "  <-- %s" % hits))

print("\n3. no simulation-only initialisation in ASIC RTL")
#  Known-safe exceptions, each with the reason spelled out.  An allowlist with
#  no justification is just a disabled check.
ALLOW_INITIAL = {
    "psd_accumulator.v":
        "the `initial` is inside generate branch G_PSD_INFER, which PSD_BRAM=1 "
        "does not elaborate -- the live branch is G_PSD_BRAM and uses sram_1r1w",
    "twiddle_rom.v":
        "the remaining `initial` is the power-up zero on idx_sr[]/quad_sr[] in "
        "generate branch G_PRE -- those are a shift register and the always "
        "block below drives them every cycle, so nothing is lost when Genus "
        "ignores it.  The ROM table itself no longer uses `initial` at all; it "
        "is folded through a localparam.  Section 3b proves both mechanically.",
}
for f, s in sorted(srcs.items()):
    body = strip(s)
    # an `initial` that assigns into an array index, or any $readmemh
    arr = re.search(r"initial[\s\S]{0,400}?\w+\s*\[\s*\w+\s*\]\s*=", body)
    rm  = re.search(r"\$readmem[hb]", body)
    if (arr or rm) and f in ALLOW_INITIAL:
        print("   --   %-38s array `initial` allowed:" % f)
        print("        %s" % ALLOW_INITIAL[f])
        continue
    ck(not arr and not rm,
       "%-38s no array `initial` / $readmemh%s" % (f,
       "" if (not arr and not rm) else "  <-- " + ("$readmemh" if rm else "initial array")))

print("\n3b. signals whose ONLY driver is an `initial` block")
#
#  THIS SECTION USED TO BE A TABLE OF MY OPINIONS AND IT WAS WRONG.
#
#  It said cordic.v's rot[] was "OK -- Genus folds this into logic; standard
#  synthesisable idiom".  Genus then said, on the real design:
#
#      Warning : Undriven signal detected. [ELABUTL-125]
#              : Undriven bits of signal 'rot[0]' in module 'cordic_pipeline12'
#
#  An `initial` that fills an array is a LUT / FF / BRAM INIT string on Xilinx,
#  so on the FPGA the table really is there.  Genus has nowhere to put it and
#  ignores the block entirely.  If nothing ELSE drives the signal, it is
#  undriven -- which synthesises to a constant.  A CORDIC with zero rotation
#  constants, a twiddle ROM of zeros, a threshold ROM of zeros.  And RTL
#  simulation keeps passing, because RTL simulation executes `initial`.
#
#  So this section no longer classifies by hand.  It DERIVES the answer: for
#  every file Genus will read, find each signal assigned inside an `initial`
#  block and check whether any `always` block or continuous assignment also
#  drives it.  If nothing does, that signal is gone in synthesis -- and that is
#  a FAIL, not a note.
#
#  A signal that IS driven elsewhere is only a power-up value.  Genus drops it,
#  so the flop starts X in gate-level simulation instead of at its `initial`
#  value.  That is worth listing (it is where post-synthesis X-propagation
#  comes from) but it is not a silicon bug, so it prints as NOTE.
#
_KEYWORDS = set("""if else begin end case casex casez endcase for while repeat
forever default posedge negedge or and not xor integer reg wire input output
inout parameter localparam function endfunction task endtask assign initial
always genvar generate endgenerate signed unsigned real time disable fork
join""".split())


def _regions(txt):
    """Yield ('initial'|'always'|'assign', body) with begin/end matched."""
    i, n = 0, len(txt)
    tok = re.compile(r"\b(initial|always(?:_ff|_comb|_latch)?|assign|function|task)\b")
    while True:
        m = tok.search(txt, i)
        if not m:
            return
        kind, j = m.group(1), m.end()
        if kind == "assign":
            k = txt.find(";", j)
            if k < 0:
                return
            yield ("assign", txt[j:k])
            i = k + 1
            continue
        if kind in ("function", "task"):
            e = re.search(r"\bend" + kind + r"\b", txt[j:])
            if not e:
                return
            i = j + e.end()          # function bodies are not drivers
            continue
        k = j
        mm = re.match(r"\s*@\s*(\*|\([^)]*\))", txt[k:], flags=re.S)
        if mm:
            k += mm.end()
        mm = re.match(r"\s*begin\b", txt[k:])
        kind = "initial" if kind == "initial" else "always"
        if mm:
            k += mm.end()
            depth, p = 1, k
            bw = re.compile(r"\b(begin|case[xz]?|fork|end|endcase|join(?:_any|_none)?)\b")
            while depth > 0:
                b = bw.search(txt, p)
                if not b:
                    return
                w = b.group(1)
                depth += 1 if (w in ("begin", "fork") or w.startswith("case")) else -1
                p = b.end()
            yield (kind, txt[k:p])
            i = p
        else:
            e = txt.find(";", k)
            if e < 0:
                return
            yield (kind, txt[k:e])
            i = e + 1


def _lhs(body):
    out = set()
    for m in re.finditer(r"([A-Za-z_]\w*)\s*(?:\[[^;]*?\])?\s*(?:<=|=)(?!=)", body):
        out.add(m.group(1))
    return out - _KEYWORDS


def initial_only(path):
    """-> (dropped, powerup) name lists for one file."""
    txt = strip(open(path, encoding="utf-8", errors="replace").read())
    declared = {}
    for m in re.finditer(r"\breg\b(?:\s+signed)?\s*(\[[^;]*?\])?\s*([A-Za-z_]\w*)"
                         r"\s*(\[[^;\]]*\])?\s*[;,=]", txt):
        declared[m.group(2)] = "array" if m.group(3) else "reg"
    init, other = set(), set()
    for kind, body in _regions(txt):
        (init if kind == "initial" else other).update(_lhs(body))
    dropped = sorted(n for n in init if n in declared and n not in other)
    powerup = sorted(n for n in init if n in declared and n in other)
    return dropped, powerup


#  Files Genus reads = every line of rtl.f that is not the testbench.  (rtl.f
#  and the Genus file list are kept identical on purpose; section 0b checks it.)
NOT_SYNTHESISED = {"adc_replay.v", "tb_cwss_asic.v"}
read_by_genus = []
if os.path.exists(FL):
    for line in open(FL, encoding="utf-8"):
        line = line.strip()
        if line.endswith(".v") and not line.startswith(("//", "-")):
            if os.path.basename(line) not in NOT_SYNTHESISED:
                read_by_genus.append(line)

dropped_total, powerup_total = 0, 0
for rel in sorted(read_by_genus):
    fp = os.path.join(ROOT, rel)
    if not os.path.exists(fp):
        continue
    dropped, powerup = initial_only(fp)
    for n in dropped:
        print("   DROPPED  %-24s %-12s -> UNDRIVEN after elaboration"
              % (os.path.basename(rel), n))
        dropped_total += 1
    for n in powerup:
        print("   note     %-24s %-12s power-up value only; starts X in gate sim"
              % (os.path.basename(rel), n))
        powerup_total += 1
ck(dropped_total == 0,
   "no signal is driven only by `initial` (%d power-up-only signal(s) noted)"
   % powerup_total)
if dropped_total:
    print("        ^ each of these becomes a CONSTANT in the netlist while RTL")
    print("          simulation keeps passing.  Shadow the file in asic/patches")
    print("          and drive the table with `assign`, the way")
    print("          asic/patches/cordic.v does.  Then confirm with:")
    print("              grep ELABUTL-125 asic/syn/log/genus_simple.log")

#  $readmemh is the same problem wearing a different hat, and it is worth
#  keeping a separate, explicit eye on.
for rel in sorted(read_by_genus):
    fp = os.path.join(ROOT, rel)
    if os.path.exists(fp) and re.search(r"\$readmem[hb]",
                                        strip(open(fp, encoding="utf-8",
                                                   errors="replace").read())):
        ck(False, "%-38s $readmem in a SYNTHESISED file" % os.path.basename(rel))

print("\n3c. black-box stub agrees with the real memory module")
#  asic/rtl/sram_1r1w_bbox.v is the same module with an empty body, read
#  INSTEAD of sram_1r1w.v by run_genus_logic.tcl so that 3.16 Mbit of arrays
#  do not get synthesised into flip-flops.  (That is what took the real run to
#  4,756,184 generic instances and 21.1 GB on a 15.2 GB machine.)
#
#  A stub that drifts from the module it replaces is worse than no stub: the
#  black box silently drops whatever port you added, and synthesis reports a
#  clean run.  So compare them, every time.
_real = os.path.join(ASIC_RTL, "sram_1r1w.v")
_bbox = os.path.join(ASIC_RTL, "sram_1r1w_bbox.v")
if not os.path.exists(_bbox):
    print("   --   no sram_1r1w_bbox.v -- run_genus_logic.tcl needs it")
elif not os.path.exists(_real):
    ck(False, "sram_1r1w.v missing")
else:
    _r = module_ports(open(_real, encoding="utf-8", errors="replace").read())
    _b = module_ports(open(_bbox, encoding="utf-8", errors="replace").read())
    if "sram_1r1w" not in _r or "sram_1r1w" not in _b:
        ck(False, "sram_1r1w not found in one of the two files")
    else:
        rp, rq = _r["sram_1r1w"]
        bp, bq = _b["sram_1r1w"]
        ck(rp == bp, "stub port list identical (%d ports)%s" % (len(rp),
           "" if rp == bp else "  <-- only in real: %s   only in stub: %s"
           % (sorted(rp - bp), sorted(bp - rp))))
        ck(rq == bq, "stub parameter list identical (%d params)%s" % (len(rq),
           "" if rq == bq else "  <-- only in real: %s   only in stub: %s"
           % (sorted(rq - bq), sorted(bq - rq))))
        _bt = strip(open(_bbox, encoding="utf-8", errors="replace").read())
        _body = _bt.split(");", 1)[1] if ");" in _bt else _bt
        ck(not re.search(r"\b(assign|always|initial|reg|wire)\b", _body),
           "stub body is empty -- a driven output would constant-propagate")
    #  And it must never be compiled alongside the real one.
    if os.path.exists(FL):
        _fl = open(FL, encoding="utf-8").read()
        ck("sram_1r1w_bbox.v" not in _fl,
           "stub is NOT in rtl.f (simulation always uses the real memory)")

print("\n3d. every SRAM macro G_MACRO instantiates actually exists")
#  This is the check that protects a three-hour Genus run.  sram_1r1w's
#  G_MACRO branch names macros by cell name; those names have to be present in
#  ALL FOUR views or the failure shows up hours later and in a different tool:
#      .lib     -> Genus cannot map it, "unresolved reference"
#      .lef     -> Innovus cannot place it
#      .v       -> gate-level simulation has no model
#  The macros come from asic/scripts/gen_sram_macros.py; if sram_macros/ is
#  absent this is a note, not a failure, because the logic-only flow does not
#  need it.
_SM = os.path.join(ROOT, "sram_macros")
_want = sorted(set(re.findall(r"\b(SRAM2P_\d+X\d+)\s+u_mem",
                             open(_real, encoding="utf-8", errors="replace").read())))
if not _want:
    print("   --   G_MACRO instantiates no macro yet (IMPL=\"BEHAV\" flow only)")
elif not os.path.isdir(_SM):
    print("   --   %d macro(s) named in G_MACRO, sram_macros/ not generated yet" % len(_want))
    print("        python3 asic/scripts/gen_sram_macros.py --out sram_macros --min-bits 4096")
else:
    import glob as _glob
    _views = {
        "slow .lib": "".join(open(f, encoding="utf-8", errors="replace").read()
                             for f in _glob.glob(os.path.join(_SM, "lib", "*slow*.lib"))),
        "fast .lib": "".join(open(f, encoding="utf-8", errors="replace").read()
                             for f in _glob.glob(os.path.join(_SM, "lib", "*fast*.lib"))),
        "lef":       "".join(open(f, encoding="utf-8", errors="replace").read()
                             for f in _glob.glob(os.path.join(_SM, "lef", "*.lef"))),
        "verilog":   "".join(open(f, encoding="utf-8", errors="replace").read()
                             for f in _glob.glob(os.path.join(_SM, "verilog", "*.v"))),
    }
    for _m in _want:
        _missing = [k for k, v in _views.items() if _m not in v]
        ck(not _missing, "%-16s present in every view%s"
           % (_m, "" if not _missing else "  <-- MISSING FROM: " + ", ".join(_missing)))
    #  and the reverse: a macro nobody instantiates is dead silicon in the .lib
    _have = sorted(set(re.findall(r"^MACRO (SRAM2P_\d+X\d+)", _views["lef"], re.M)))
    _extra = [m for m in _have if m not in _want]
    if _extra:
        print("   note generated but never instantiated: %s" % ", ".join(_extra))
        print("        (harmless -- they are only read, not placed)")

print("\n3e. sequential registers with NO reset of any kind")
#
#  THIS SECTION EXISTS BECAUSE SECTION 3b WAS NOT ENOUGH.
#
#  3b finds registers whose power-up value comes only from `initial`.  It found
#  cordic_rotation.v's valid_pipe and printed it as a NOTE -- "power-up value
#  only; starts X in gate sim" -- for days before anyone ran gate-level
#  simulation.  When it finally ran, that X reached
#      pu_valid_out <= valid_d1 && above_cfar && above_floor
#  and the design reported 12 detections instead of 5, every one with agree = 0.
#
#  The note was right.  It just was not a FAIL, and the signal it named was a
#  VALID chain, not a datapath.  So this section asks the question from the
#  other side: which flops have no reset at all, whether or not anyone wrote an
#  `initial` for them?  Every one of those starts X in the netlist.  Most are
#  harmless -- a pipeline register whose X is masked by a valid that IS reset,
#  and which flushes in a few clocks.  The dangerous ones are the flops that ARE
#  that valid.
#
#  So this cannot be fully automatic: "is this signal a control signal" is a
#  judgement.  What IS automatic is the inventory -- nothing may be reset-free
#  without an entry below saying why that is safe.  A new reset-free register
#  fails the check until someone writes the reason down.
#
#  Async reset (negedge in the sensitivity list) and synchronous reset (if(!rst)
#  at the top of a posedge-only block) both count as reset.  A reset branch that
#  writes an array through a loop index counts for the whole array.
#
MASKED_OK = {
    # file                      signal            why a reset is not needed
    ("sram_1r1w.v",            "mem"):        "the array; the SELF_CLR pass walks every address after reset",
    ("sram_1r1w.v",            "q_r"):        "read data; clr_d forces it to zero for the whole clear pass",
    ("von_mises_rom.v",   "threshold_out"):   "ROM output, 1 clock behind a reset-clean pfa_sel",
    ("psd_accumulator.v",      "bin_p0"):     "data half; masked by acq_v_d1/ro_v_d1, which ARE reset (RST_CTRL)",
    ("psd_accumulator.v",      "bin_p1"):     "data half; masked by acq_v_d1/ro_v_d1, which ARE reset (RST_CTRL)",
    ("psd_accumulator.v",      "ener_p0"):    "data half; masked by acq_v_d1",
    ("psd_accumulator.v",      "ener_p1"):    "data half; masked by acq_v_d1",
    ("psd_accumulator.v",      "first_p0"):   "data half; only sampled when acq_v_d1 is high",
    ("psd_accumulator.v",      "first_p1"):   "data half; only sampled when acq_v_d1 is high",
    ("psd_accumulator.v",      "ram"):        "G_PSD_INFER only; PSD_BRAM=1 does not elaborate it",
    ("psd_accumulator.v",      "rd_i0"):      "G_PSD_INFER only; PSD_BRAM=1 does not elaborate it",
    ("psd_accumulator.v",      "rd_i1"):      "G_PSD_INFER only; PSD_BRAM=1 does not elaborate it",
    ("psd_accumulator.v",      "lu_i0"):      "G_PSD_INFER only; PSD_BRAM=1 does not elaborate it",
    ("psd_accumulator.v",      "lu_i1"):      "G_PSD_INFER only; PSD_BRAM=1 does not elaborate it",
    ("psd_accumulator.v",  "lu_scaled_q"):    "port-B product pipeline; consumed only under lu_en",
    ("psd_accumulator.v",      "lu_data"):    "port-B result; consumed only under lu_en",
    ("twiddle_rom.v",          "idx_sr"):     "PRE-deep SR; flushes long before cordic_rdy, which IS reset",
    ("twiddle_rom.v",         "quad_sr"):     "PRE-deep SR; flushes long before cordic_rdy, which IS reset",
    ("twiddle_rom.v",           "tab_q"):     "ROM pipeline, 1 clock behind the reset-clean idx_q",
    ("twiddle_rom.v",          "tab_qq"):     "ROM pipeline, 2 clocks behind the reset-clean idx_q",
    ("cordic_rotation.v",    "bin_pipe"):     "same depth and enable as valid_pipe, which IS reset (RST_VALID)",
    ("cordic_rotation.v",           "x"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("cordic_rotation.v",           "y"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("cordic_rotation.v",           "z"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("cordic_vectoring_two.v","bin_pipe"):    "same depth and enable as valid_pipe, which IS reset (RST_VALID)",
    ("cordic_vectoring_two.v",      "x"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("cordic_vectoring_two.v",      "y"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("cordic_vectoring_two.v",      "z"):     "datapath; masked by valid_pipe, which IS reset (RST_VALID)",
    ("mult_r22sdf.v",              "*"):      "CMULT3 pipeline; every consumer is gated by the FFT rdy chain",
    ("psd_energy.v",               "*"):      "|.|^2 pipeline; energy_in is sampled only when acq_v_d1 is high",
    ("reporting_channel.v",    "rd_freq"):    "list read data; median_estimator_m2 reads only idx < count",
    ("reporting_channel.v",      "rd_wb"):    "list read data; median_estimator_m2 reads only idx < count",
    ("reporting_channel.v",     "rd_psd"):    "list read data; median_estimator_m2 reads only idx < count",
    ("reporting_channel.v",      "mem_f"):    "written before read: count is reset and counts only real writes",
    ("reporting_channel.v",      "mem_w"):    "written before read: count is reset and counts only real writes",
    ("reporting_channel.v",      "mem_p"):    "written before read: count is reset and counts only real writes",
}

def _blk(txt, k):
    """balanced begin/end from position k, or the single statement there.

    A bare statement ends at the first `;` AT PAREN DEPTH ZERO.  Stopping at the
    first `;` full stop reads
        if (!sys_nrst) for (li = 0; li < N; li = li + 1) lag_pipe[li] <= 0;
    as `for (li = 0;` and concludes lag_pipe has no reset.  It does.
    """
    if txt[k:k+5] != "begin":
        d, j = 0, k
        while j < len(txt):
            c = txt[j]
            if c == "(": d += 1
            elif c == ")": d -= 1
            elif c == ";" and d <= 0: return txt[k:j+1]
            j += 1
        return txt[k:]
    d = 0
    for m in re.finditer(r"\b(begin|end)\b", txt[k:]):
        d += 1 if m.group(1) == "begin" else -1
        if d == 0:
            return txt[k:k+m.end()]
    return txt[k:]

def _always(txt):
    for m in re.finditer(r"\balways\b", txt):
        i = m.end()
        while i < len(txt) and txt[i] in " \t\n": i += 1
        head = ""
        if txt[i:i+1] == "@":
            i += 1
            while i < len(txt) and txt[i] in " \t\n": i += 1
            if txt[i:i+1] == "(":
                d, j = 0, i
                while j < len(txt):
                    if txt[j] == "(": d += 1
                    elif txt[j] == ")":
                        d -= 1
                        if d == 0: j += 1; break
                    j += 1
                head, i = txt[i:j], j
        while i < len(txt) and txt[i].isspace(): i += 1
        yield head, _blk(txt, i)

def _lhs(body):
    """{(name, first-index-text)} for every NON-BLOCKING ASSIGNMENT in body.

    Two things a regex gets wrong and this does not:
      * `<=` inside parentheses is the LESS-THAN-OR-EQUAL OPERATOR, not an
        assignment.  `wire [15:0] d01_w = (d0_s3 <= d1_s3) ? ... ;` is a
        comparison, and reading it as an assignment invents a reset-free
        register called d01_w that does not exist.
      * indices nest.  `mem_f[count[LIST_LOG2-1:0]] <= wr_freq` has brackets
        inside brackets, so [^\]]* stops in the wrong place and the assignment
        is missed entirely.
    """
    out, d, i, n = set(), 0, 0, len(body)
    while i < n:
        c = body[i]
        if c == "(": d += 1; i += 1; continue
        if c == ")": d -= 1; i += 1; continue
        if c == "<" and body[i:i+2] == "<=" and d <= 0:
            j = i - 1
            while j >= 0 and body[j] in " \t\n": j -= 1
            idx = ""
            while j >= 0 and body[j] == "]":          # walk back over [..][..]
                depth, e = 0, j
                while j >= 0:
                    if body[j] == "]": depth += 1
                    elif body[j] == "[":
                        depth -= 1
                        if depth == 0: break
                    j -= 1
                idx = body[j:e+1]
                j -= 1
                while j >= 0 and body[j] in " \t\n": j -= 1
            e = j
            while j >= 0 and (body[j].isalnum() or body[j] == "_"): j -= 1
            name = body[j+1:e+1]
            if name and not name[0].isdigit():
                out.add((name, idx))
            i += 2; continue
        i += 1
    return out

FL_FILES = []
for line in open(FL, encoding="utf-8"):
    line = line.strip()
    if line.endswith(".v") and not line.startswith("//") \
       and "tb_" not in line and "adc_replay" not in line:
        FL_FILES.append(line)

unreset, reset_ix, checked_files = [], {}, 0
for rel in FL_FILES:
    fp = os.path.join(ROOT, rel)
    if not os.path.exists(fp): continue
    checked_files += 1
    src = open(fp, encoding="utf-8", errors="replace").read()
    src = re.sub(r"//\s*synthesis\s+translate_off.*?//\s*synthesis\s+translate_on",
                 "", src, flags=re.S | re.I)
    body = strip(src)
    base = os.path.basename(rel)
    for head, blk in _always(body):
        if "posedge" not in head and "negedge" not in head: continue
        rst, m = None, None
        for a in re.finditer(r"negedge\s+([A-Za-z_]\w*)", head): rst = a.group(1)
        if rst:
            m = re.search(r"if\s*\(\s*[!~]\s*" + re.escape(rst) + r"\s*\)", blk)
        if m is None:                                   # synchronous reset?
            m2 = re.search(r"if\s*\(\s*[!~]\s*([A-Za-z_]\w*)\s*\)", blk)
            if m2 and m2.start() < 40: m = m2
        if m is None:
            for n, ix in sorted(_lhs(blk)): unreset.append((base, n, ix))
            continue
        k = m.end()
        while k < len(blk) and blk[k].isspace(): k += 1
        rb = _blk(blk, k)
        rset = _lhs(rb)
        for n, ix in rset: reset_ix.setdefault((base, n), set()).add(ix)
        rnames = {n for n, _ in rset}
        rix = {}
        for n, ix in rset: rix.setdefault(n, set()).add(ix)
        for n, ix in sorted(_lhs(blk.replace(rb, "", 1))):
            if (n, ix) in rset: continue
            if n in rnames and any(
                    i2 and not re.fullmatch(r"\[\s*\d+\s*\]", i2) for i2 in rix[n]):
                continue                                # for-loop reset covers the array
            unreset.append((base, n, ix))

#  A generate-if with a reset branch and a reset-free branch (RST_VALID = 0,
#  RST_CTRL = 0) puts BOTH in the source, so the reset-free one is always here.
#  Elaboration picks one; this reads text.  So an assignment is covered when
#  SOME always block in the same file resets that signal AT THE SAME INDEX --
#  or at a symbolic index, which is a for-loop reset over the whole array.
#
#  "at the same index" is the whole check.  rtl/cordic_rotation.v resets
#  valid_pipe[0] and leaves valid_pipe[1..ITER] alone; a rule that asked only
#  "is valid_pipe reset anywhere" would call that covered and wave through the
#  exact bug this section was written for.  The regression is in the comment
#  block at the top: put rtl/cordic_rotation.v back in asic/patches/ and this
#  must fail, naming valid_pipe.
def _covered(f, n, ix):
    s = reset_ix.get((f, n))
    if not s: return False
    if ix in s: return True
    return any(i2 and not re.fullmatch(r"\[\s*\d+\s*\]", i2) for i2 in s)

unreset = [(f, n) for f, n, ix in unreset if not _covered(f, n, ix)]
undoc = sorted({(f, n) for f, n in unreset
                if (f, n) not in MASKED_OK and (f, "*") not in MASKED_OK})
for f, n in sorted({(f, n) for f, n in unreset}):
    why = MASKED_OK.get((f, n)) or MASKED_OK.get((f, "*"))
    if why: print("   --   %-26s %-16s %s" % (f, n, why))
ck(not undoc, "%d file(s) scanned; every reset-free register is accounted for%s"
   % (checked_files, "" if not undoc else
      "  <-- UNDOCUMENTED: " + ", ".join("%s:%s" % x for x in undoc)))
if undoc:
    print("        A reset-free flop starts X in the gate netlist.  Either give it a")
    print("        reset, or add it to MASKED_OK with the reason its X cannot reach a")
    print("        decision.  Do not just add the name.")

print("\n4. instance <-> module port cross-check")
# module database: asic/rtl + asic/patches + the untouched core rtl
db = {}
for d in (CORE_RTL, PATCHED, ASIC_RTL):      # later dirs shadow earlier
    for f in vfiles(d):
        db.update(module_ports(open(os.path.join(d, f), encoding="utf-8", errors="replace").read()))
print("   (%d modules in the database)" % len(db))

INST_RE = re.compile(r"\b(\w+)\s*(?:#\s*\((?P<par>[^;]*?)\)\s*)?(\w+)\s*\(\s*(?P<con>\.[^;]*?)\)\s*;", re.S)
checked = 0
for f, s in sorted(srcs.items()):
    body = strip(s)
    for m in INST_RE.finditer(body):
        mod, inst = m.group(1), m.group(3)
        if mod not in db:            # not one of ours (or a keyword match)
            continue
        if mod in ("if", "else", "case", "begin", "for", "while"):
            continue
        conns = set(re.findall(r"\.(\w+)\s*\(", m.group("con")))
        pars  = set(re.findall(r"\.(\w+)\s*\(", m.group("par") or ""))
        ports, params = db[mod]
        extra   = conns - ports
        missing = ports - conns
        badpar  = pars - params
        okmsg = "%-26s -> %-34s %d ports" % (inst, mod, len(conns))
        problems = []
        if extra:   problems.append("connects non-existent %s" % sorted(extra))
        if missing: problems.append("leaves %s UNCONNECTED" % sorted(missing))
        if badpar:  problems.append("overrides unknown param %s" % sorted(badpar))
        ck(not problems, okmsg + ("" if not problems else "  <-- " + "; ".join(problems)))
        checked += 1
print("   (%d instantiations checked)" % checked)

print("\n" + "=" * 66)
if fails:
    print(" %d CHECK(S) FAILED" % len(fails))
    for f in fails: print("   - " + f)
    sys.exit(1)
print(" ASIC RTL STRUCTURAL CHECKS PASS")
print(" (still run `xrun -compile` on real tools before trusting anything)")
print("=" * 66)
