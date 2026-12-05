#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  check_tcl.py -- catch the class of mistake that has now cost three Genus runs.
#
#  It cannot type-check Tcl and it cannot know your Genus release's attribute
#  list.  What it CAN do, in under a second, is the three things that actually
#  went wrong:
#
#    1. unbalanced {} [] or "" -- a syntax error Genus only finds when it
#       reaches that line, which may be five hours in;
#    2. native-Innovus option spellings in a file Genus reads (-T,
#       -qx_tech_file, -preRoute_res ...) -- this is what threw
#           Error : ... [TUI-64] [create_rc_corner] ... '-T'
#    3. raw set_db on an attribute that a release may not have, outside a
#       catch -- TUI-182 territory.  gx_set exists for exactly this.
#
#      python3 asic/scripts/check_tcl.py
# -----------------------------------------------------------------------------
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ASIC = os.path.dirname(HERE)

#  Options that only native Innovus accepts.  Harmless inside run_innovus.tcl,
#  fatal in anything Genus sources.
INNOVUS_ONLY = {
    "-T":              "-temperature",
    "-qx_tech_file":   "-qrc_tech",
    "-preRoute_res":   "-pre_route_res",
    "-preRoute_cap":   "-pre_route_cap",
    "-postRoute_res":  "-post_route_res",
    "-postRoute_cap":  "-post_route_cap",
    #  create_delay_corner takes a library set directly only in native Innovus.
    #  Stylus wants -timing_condition, built by create_timing_condition.
    #  NB the plural -library_sets IS the Stylus spelling and must not match.
    "-library_set":    "-timing_condition (via create_timing_condition)",
}
#  Files Genus reads.  run_innovus.tcl is deliberately not in this list.
GENUS_FILES = ("mmmc_syn.tcl", "run_genus.tcl", "run_genus_logic.tcl",
               "probe_mmmc.tcl", "post_reports.tcl",
               "run_genus_simple.tcl", "run_manifest.tcl", "lib_setup.tcl",
               "genus_compat.tcl", "report_all.tcl", "report_mem_manifest.tcl")

#  Option VALUES that only native Innovus accepts.  Note the distinction from
#  INNOVUS_ONLY above: Genus HAS -path_type, it just does not have this value.
#  That is why the 12 Sep run's report set came out as one empty file --
#      report_timing ... -path_type full_clock_expanded
#      The supported values for -path_type are 'full_clock', 'endpoint',
#      'full' and 'summary'
#  -- the command parsed, the option parsed, and the value did not.
INNOVUS_ONLY_VALUES = {
    ("-path_type", "full_clock_expanded"):
        "Genus takes only full_clock, endpoint, full, summary "
        "(full_clock is the equivalent)",
}

#  set_db attributes proven to exist by a completed run.  Anything else gets a
#  note telling you to use gx_set, which catches.
#  Attributes this Genus release does NOT have.  Each cost a run.  Raw set_db
#  on one is fatal (TUI-182); gx_set survives it.
ABSENT_IN_2114 = {
    "lp_clock_gating_cell":      "TUI-182 -- Genus picks TLATNTSCAX2 itself",
    "lp_clock_gating_style":     "TUI-182 -- the default is already latch-based",
    "lp_clock_gating_min_flops": "TUI-182 -- the default minimum is 3",
    "hdl_search_path":           "legacy name; Stylus wants init_hdl_search_path",
    "lib_search_path":           "legacy name; Stylus wants init_lib_search_path",
}

#  Valid options, transcribed from Genus 21.14's OWN usage output when it
#  rejected a wrong one.  Not guessed -- every entry here was printed by the
#  tool.  Add to this table whenever Genus prints another usage block; that is
#  how this file stops being a source of six-hour surprises.
KNOWN_OPTIONS = {
    "check_design": {
        "-undriven", "-unloaded", "-unloaded_comb", "-multiple_driver",
        "-unresolved", "-constant", "-through_tie_cell", "-feedthrough",
        "-assigns", "-all", "-preserved", "-physical_only", "-logical_only",
        "-lib_lef_consistency", "-report_scan_pins", "-skip_scan_pins",
        "-skip_async_pins", "-vname", "-threshold_fanout",
        "-only_user_hierarchy", "-long_module_name", "-combo_loops", "-status",
    },
    "create_rc_corner": {
        "-name", "-temperature", "-qrc_tech", "-cap_table", "-pre_route_res",
        "-pre_route_cap", "-post_route_res", "-post_route_cap",
        "-post_route_cross_cap", "-pre_route_clock_res", "-pre_route_clock_cap",
        "-post_route_clock_res", "-post_route_clock_cap",
    },
    #  report_timing -- transcribed VERBATIM from the usage block Genus 21.14
    #  printed on 12 Sep 2026 when it rejected '-early'.  Note what is NOT
    #  here: -early, -late, -check_type, -view (it is -viewS, plural).  Genus
    #  reports maximum-delay paths only; minimum-delay (hold) analysis is an
    #  Innovus post-CTS activity, which is the correct place for it anyway.
    "report_timing": {
        "-fields", "-output_format", "-path_type", "-split_delay",
        "-stage_delay", "-hpins", "-nets", "-exception_data", "-unconstrained",
        "-physical", "-user_derate", "-user_mean_derate", "-user_sigma_derate",
        "-incr_derate", "-gui", "-max_paths", "-nworst", "-logic_levels",
        "-skip_buf", "-skip_inv", "-logic_levels_tcl_list", "-max_slack",
        "-min_slack", "-paths", "-domain", "-views", "-collection",
        "-from", "-from_rise", "-from_fall",
        "-through", "-through_rise", "-through_fall",
        "-not_through", "-not_through_rise", "-not_through_fall",
        "-to", "-to_rise", "-to_fall",
        "-capture_clock_pins", "-capture_clock_pins_rise_clock",
        "-capture_clock_pins_fall_clock", "-capture_clock_pins_rise_pin",
        "-capture_clock_pins_fall_pin",
        "-exceptions", "-group", "-timing_bin", "-timing_path", "-lint",
    },
    "create_delay_corner": {
        "-name", "-timing_condition", "-early_timing_condition",
        "-late_timing_condition", "-rc_corner", "-early_rc_corner",
        "-late_rc_corner", "-temperature_files", "-early_temperature_files",
        "-late_temperature_files", "-irdrop_files", "-early_irdrop_files",
        "-late_irdrop_files", "-si_enabled",
    },
}

#  report_timing options that Innovus has and Genus 21.14 does not.  These
#  appear legitimately inside an [in_innovus] branch, so they are NOTES, not
#  failures -- but a note is enough to make you look, which is all that was
#  needed to avoid three screens of usage text mid-run.
NOT_IN_GENUS_REPORT_TIMING = {
    "-early":      "Genus reports max-delay paths only; hold is post-CTS in Innovus",
    "-late":       "Genus reports max-delay paths only -- -late is implicit",
    "-check_type": "not a Genus option",
}

#  Attributes that must be set BEFORE the first read_mmmc / elaborate.  Setting
#  lp_insert_clock_gating after read_mmmc produces only POPT-104, a WARNING, and
#  the run continues and hands you a netlist with no clock gating in it.
MUST_PRECEDE_DESIGN = ("lp_insert_clock_gating", "lp_clock_gating_prefix",
                       "lp_clock_gating_cell")

PROVEN_SET_DB = {
    "information_level", "max_cpus_per_server", "super_thread_servers",
    "interconnect_mode", "lp_insert_clock_gating", "lp_clock_gating_prefix",
    "hdl_error_on_blackbox", "auto_super_thread",
    "init_lib_search_path", "init_hdl_search_path", "is_read_mmmc_flow",
}

fails, notes = [], []


def strip_tcl(src):
    """Remove comments and the contents of quoted strings, so their braces and
    brackets do not count toward the balance."""
    out, i, n = [], 0, len(src)
    in_comment = in_str = False
    prev_significant = "\n"
    while i < n:
        c = src[i]
        if c == "\\" and i + 1 < n:            # escaped anything: drop the pair
            i += 2
            continue
        if in_comment:
            if c == "\n":
                in_comment = False
                out.append(c)
            i += 1
            continue
        if in_str:
            if c == '"':
                in_str = False
            else:
                out.append(" ")
            i += 1
            continue
        if c == "#" and prev_significant in "\n;{":
            in_comment = True
            i += 1
            continue
        if c == '"':
            in_str = True
            i += 1
            continue
        out.append(c)
        if not c.isspace():
            prev_significant = c
        elif c == "\n":
            prev_significant = "\n"
        i += 1
    return "".join(out)


def balance(path):
    src = strip_tcl(open(path, encoding="utf-8", errors="replace").read())
    depth = {"{": 0, "[": 0}
    line = 1
    for ch in src:
        if ch == "\n":
            line += 1
        elif ch == "{":
            depth["{"] += 1
        elif ch == "}":
            depth["{"] -= 1
            if depth["{"] < 0:
                return "extra '}' at line %d" % line
        elif ch == "[":
            depth["["] += 1
        elif ch == "]":
            depth["["] -= 1
            if depth["["] < 0:
                return "extra ']' at line %d" % line
    if depth["{"]:
        return "%d unclosed '{'" % depth["{"]
    if depth["["]:
        return "%d unclosed '['" % depth["["]
    return None


def scan(path):
    name = os.path.basename(path)
    rel = os.path.relpath(path, os.path.dirname(ASIC))

    #  Whole-file text, for checks that need context a single line cannot give:
    #  whether a fallback spelling exists elsewhere in the file, and whether
    #  this file is an MMMC flow at all.
    src = open(path, encoding="utf-8", errors="replace").read()
    uses_mmmc = (name in GENUS_FILES
                 and re.search(r"^\s*read_mmmc\b", src, re.M) is not None)

    #  Ordering: low-power attributes must precede the first design object.
    if os.path.basename(path) in GENUS_FILES:
        src_lines = open(path, encoding="utf-8", errors="replace").readlines()
        first_design = None
        for i, l in enumerate(src_lines, 1):
            if l.lstrip().startswith("#"):
                continue
            if re.match(r"\s*(read_mmmc|elaborate)\b", l):
                first_design = (i, l.split()[0])
                break
        if first_design:
            for i, l in enumerate(src_lines, 1):
                if l.lstrip().startswith("#") or i < first_design[0]:
                    continue
                m = re.match(r"\s*(?:set_db|gx_set)\s+([a-z_][a-z_0-9]*)\s", l)
                if m and m.group(1) in MUST_PRECEDE_DESIGN:
                    fails.append("%s:%d  %s is set AFTER %s on line %d.  Genus "
                                 "answers POPT-104 and SILENTLY skips it -- the "
                                 "netlist then has no clock gating."
                                 % (os.path.relpath(path, os.path.dirname(ASIC)),
                                    i, m.group(1), first_design[1],
                                    first_design[0]))

    err = balance(path)
    if err:
        fails.append("%s: %s" % (rel, err))
    else:
        print("   ok   %-34s braces balanced" % rel)

    if name not in GENUS_FILES:
        return
    #  Lines inside a `proc gx_*` body are the compatibility shims themselves:
    #  carrying BOTH spellings is the whole point of them, so they are exempt.
    #  Everywhere else, a native-Innovus option is a dead run.
    in_shim = False
    shim_depth = 0
    for n, raw in enumerate(open(path, encoding="utf-8", errors="replace"), 1):
        if raw.lstrip().startswith("#"):
            continue
        line = raw
        if not in_shim and re.match(r"\s*proc\s+gx_\w+", line):
            in_shim = True
            shim_depth = 0
        if in_shim:
            shim_depth += line.count("{") - line.count("}")
            if shim_depth <= 0 and not re.match(r"\s*proc\s+gx_\w+", line):
                in_shim = False
            elif shim_depth <= 0:
                in_shim = False
            continue

        m = re.match(r"\s*([a-z_]+)\s+(-.*)", line)
        if m and m.group(1) in KNOWN_OPTIONS:
            valid = KNOWN_OPTIONS[m.group(1)]
            for opt in re.findall(r"(?<![\w-])(-[a-z_]+)", m.group(2)):
                if opt not in valid:
                    fails.append("%s:%d  %s has no option %s.  Genus 21.14 "
                                 "accepts: %s"
                                 % (rel, n, m.group(1), opt,
                                    ", ".join(sorted(valid)[:6]) + ", ..."))

        for bad, good in INNOVUS_ONLY.items():
            if re.search(r"(?<![\w-])%s(?![\w-])" % re.escape(bad), line):
                fails.append("%s:%d  native-Innovus option %s in a file Genus "
                             "reads -- Genus wants %s" % (rel, n, bad, good))

        #  Innovus-only option VALUES.  Downgraded to a note when the same file
        #  also carries the Genus spelling, because report_all.tcl legitimately
        #  holds both: an [in_innovus] branch, and rpt_try fallback lists whose
        #  FIRST entry may be the Innovus spelling by design.
        #  A `puts` is documentation, not a command.  The hold-report file
        #  this flow writes quotes the Innovus spelling on purpose.
        if "report_timing" in line and not re.match(r"\s*puts(\s|$)", line):
            tail = line[line.index("report_timing"):]
            for opt, why in NOT_IN_GENUS_REPORT_TIMING.items():
                if re.search(r"(?<![\w-])%s(?![\w-])" % re.escape(opt), tail):
                    notes.append("%s:%d  report_timing %s -- %s.  Fine inside an "
                                 "[in_innovus] branch; a dead run anywhere else."
                                 % (rel, n, opt, why))
            for opt in re.findall(r"(?<![\w-])(-[a-z_]+)", tail):
                if (opt not in KNOWN_OPTIONS["report_timing"]
                        and opt not in NOT_IN_GENUS_REPORT_TIMING):
                    fails.append("%s:%d  report_timing has no option %s on "
                                 "Genus 21.14." % (rel, n, opt))

        for (opt, val), why in INNOVUS_ONLY_VALUES.items():
            if re.search(r"%s\s+%s(?![\w-])" % (re.escape(opt), re.escape(val)),
                         line):
                has_fallback = re.search(
                    r"%s\s+(full_clock|endpoint|full|summary)(?![\w-])"
                    % re.escape(opt), src) is not None
                msg = ("%s:%d  %s %s -- %s" % (rel, n, opt, val, why))
                if has_fallback:
                    notes.append(msg + "; a Genus spelling is present "
                                 "elsewhere in this file, so check it is a "
                                 "fallback and not the only path")
                else:
                    fails.append(msg + ".  There is NO Genus spelling anywhere "
                                 "in this file -- this report will not run.")

        #  write_sdc under MMMC.  Genus refuses a bare write_sdc the moment the
        #  design has more than one analysis view (SDC-20) -- and it refuses it
        #  AFTER the redirect has created the file, so what you get is a
        #  zero-byte .sdc that looks written.  gx_write_sdc handles this.
        if uses_mmmc and re.match(r"\s*write_sdc(\s|$)", line) \
                and "-view" not in line:
            fails.append("%s:%d  bare write_sdc in an MMMC flow -- SDC-20, and "
                         "it leaves a zero-byte .sdc behind.  Use gx_write_sdc, "
                         "or pass -view." % (rel, n))
        m = re.match(r"\s*set_db\s+([a-z_][a-z_0-9]*)\s", line)
        if m:
            attr = m.group(1)
            if attr in ABSENT_IN_2114:
                fails.append("%s:%d  raw set_db %s -- this attribute does not "
                             "exist on Genus 21.14 (%s).  Use gx_set, or drop it."
                             % (rel, n, attr, ABSENT_IN_2114[attr]))
            elif attr not in PROVEN_SET_DB:
                notes.append("%s:%d  set_db %s -- not proven on this Genus; "
                             "gx_set would catch a TUI-182" % (rel, n, attr))



def check_mmmc(path):
    """Cross-check the MMMC object graph.

    The spelling checks above cannot see a command that is not there.  A
    delete-and-rewrite edit dropped the whole RC-corner block once, and the
    failure surfaced three commands later as

        Error : A required object parameter could not be found. [TUI-61]
              : An object of type 'rc_corner' named 'RC_worst' could not be
                found.

    which reads like a spelling problem and is not one.  So: every object an
    MMMC command REFERENCES must be CREATED somewhere in the same file.
    """
    rel = os.path.relpath(path, os.path.dirname(ASIC))
    src = open(path, encoding="utf-8", errors="replace")
    lines = [l for l in src if not l.lstrip().startswith("#")]
    text = "".join(lines)

    made = {"library_set": set(), "rc_corner": set(), "delay_corner": set(),
            "constraint_mode": set(), "analysis_view": set()}
    used = {"library_set": set(), "rc_corner": set(), "delay_corner": set(),
            "constraint_mode": set(), "analysis_view": set()}

    for kind, cmd in (("library_set", "create_library_set"),
                      ("rc_corner", "create_rc_corner"),
                      ("delay_corner", "create_delay_corner"),
                      ("constraint_mode", "create_constraint_mode"),
                      ("analysis_view", "create_analysis_view")):
        for m in re.finditer(cmd + r"\s+-name\s+(\$?[\w{}$]+)", text):
            if not m.group(1).startswith("$"):
                made[kind].add(m.group(1))

    #  Calls through the gx_ wrappers create objects too.  Their first argument
    #  is the object name, by the convention the wrappers are written to.
    for m in re.finditer(r"^\s*gx_rc_corner\s+(\w+)", text, re.M):
        made["rc_corner"].add(m.group(1))
    for m in re.finditer(r"^\s*gx_delay_corner\s+(\w+)\s+(\w+)\s+(\w+)", text, re.M):
        made["delay_corner"].add(m.group(1))
        used["library_set"].add(m.group(2))
        used["rc_corner"].add(m.group(3))

    for m in re.finditer(r"-rc_corner\s+(\w+)", text):
        used["rc_corner"].add(m.group(1))
    for m in re.finditer(r"-library_sets?\s+\{?\s*(\w+)", text):
        if not m.group(1).startswith("$"):
            used["library_set"].add(m.group(1))
    for m in re.finditer(r"-delay_corner\s+(\w+)", text):
        used["delay_corner"].add(m.group(1))
    for m in re.finditer(r"-constraint_mode\s+(\w+)", text):
        used["constraint_mode"].add(m.group(1))
    for m in re.finditer(r"set_analysis_view.*", text):
        for v in re.findall(r"\{([\w\s]+)\}", m.group(0)):
            used["analysis_view"].update(v.split())

    #  Names that only ever appear inside a gx_ wrapper body are parameters,
    #  not objects.  Drop anything that is a known proc argument name.
    for kind in used:
        used[kind] -= {"name", "libset", "rc", "tc"}

    ok = True
    for kind in made:
        missing = sorted(used[kind] - made[kind])
        if missing:
            ok = False
            for name in missing:
                fails.append("%s: %s '%s' is USED but never created -- the "
                             "command that builds it is missing from the file"
                             % (rel, kind, name))
        unused = sorted(made[kind] - used[kind])
        if unused and kind in ("rc_corner", "delay_corner", "library_set"):
            notes.append("%s: %s '%s' is created but never referenced"
                         % (rel, kind, ", ".join(unused)))
    if ok:
        print("   ok   %-34s MMMC object graph complete" % rel)
        for kind in ("library_set", "rc_corner", "delay_corner",
                     "constraint_mode", "analysis_view"):
            if made[kind]:
                print("        %-16s %s" % (kind, ", ".join(sorted(made[kind]))))


print("\nTcl structural checks")
print("=" * 66)
targets = []
for sub in ("syn", "pnr", "scripts", "setup", "signoff"):
    d = os.path.join(ASIC, sub)
    if os.path.isdir(d):
        targets += [os.path.join(d, f) for f in sorted(os.listdir(d))
                    if f.endswith(".tcl") or f.endswith(".sdc")]
for t in targets:
    scan(t)

_mmmc = os.path.join(ASIC, "syn", "mmmc_syn.tcl")
if os.path.exists(_mmmc):
    print()
    check_mmmc(_mmmc)

if notes:
    print()
    for x in notes:
        print("   note " + x)
print()
if fails:
    for x in fails:
        print("   FAIL " + x)
    print("\n%d PROBLEM(S) -- fix before starting a run.\n" % len(fails))
    sys.exit(1)
print("ALL TCL STRUCTURAL CHECKS PASS\n")
