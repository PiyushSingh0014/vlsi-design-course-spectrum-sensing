#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  gen_floorplan.py -- a DETERMINISTIC macro floorplan for HE-MCWSS M = 2.
#
#      python3 asic/scripts/gen_floorplan.py
#          --lef sram_macros/lef/sram_macros.lef
#          --memories asic/syn/rpt/syn_50_memories.rpt
#          --std-area 975892 --out asic/pnr/macro_place.tcl
#
#  WHY THIS EXISTS, AND WHY IT IS THE THING WORTH BUILDING RIGHT NOW.
#
#  The synthesis timing report says the critical path is 26 levels of logic
#  carrying 4110 ps, against 2601 ps of the SAME logic when wire delay was not
#  modelled at all.  The depth barely moved (24 -> 26 levels); the mean LOAD
#  went from 1.1 fF to 9.8 fF and the mean delay per level from 108 ps to
#  158 ps.  The extra 1.5 ns is capacitance, and capacitance is wire, and wire
#  is the floorplan.  syn_opt already spent 34,503 inverters and buffers --
#  13.4% of every instance in the design -- trying to buffer its way out of it.
#
#  run_innovus.tcl currently falls back to
#      place_design -concurrent_macros ; refine_macro_place
#  when no saved floorplan exists.  Automatic macro placement on FORTY hard
#  blocks that make up 75.5% of the die area is a lottery, and the one thing
#  you cannot afford on this design is a lottery, because the wire delay it
#  decides is the number the whole chapter rests on.
#
#  THE STRUCTURE THIS DESIGN HANDS YOU, FREE.
#
#  node_1 and node_2 are independent and almost exactly the same size --
#  792,694 um2 against 794,414 um2 in syn_20_area_hier.rpt, 0.2% apart.  So the
#  die splits in two and each half is a mirror of the other.  Within a node the
#  macros fall into two groups that have nothing to do with each other:
#
#    BACK END (9 x 8192X16 + 1 x 8192X28, all 400.14 um tall)
#        the six vector accumulators, the three phase-difference lag lines and
#        the PSD RAM.  Touched at READOUT rate, not every cycle.  They are also
#        two thirds of the macro area, so they go to the OUTER edge where they
#        are out of the datapath's way.
#
#    FFT DELAY LINES (2 x 4096X21, 2 x 2048X21, 2 x 1024X21, 2 x 512X21,
#                     2 x 256X21)
#        the R2^2SDF feedback stores.  These ARE in the loop, so they sit at
#        the INNER edge, against the central standard-cell spine where the
#        butterflies and the CMULT3 multipliers will be placed.
#
#  Everything below is shelf-packed, then CHECKED: no overlaps, nothing outside
#  the core, every origin on the site grid.  The checks are the point -- a
#  floorplan that silently overlaps two macros fails in Innovus twenty minutes
#  later, and a floorplan that is off-grid gives you standard-cell rows that do
#  not line up and a routing mess you will blame on something else.
# -----------------------------------------------------------------------------
import argparse, os, re, sys

SITE_W   = 0.2      # CoreSite width  -- x origins snap to this
ROW_H    = 1.71     # CoreSite height -- y origins snap to this, so the std
                    # cell rows either side of a macro stay in phase
MFG_GRID = 0.005


def snap(v, g):
    return round(round(v / g) * g, 4)


def read_lef_sizes(path):
    """MACRO name / SIZE w BY h, straight out of the LEF."""
    sizes, cur = {}, None
    for line in open(path, encoding="utf-8", errors="replace"):
        m = re.match(r"\s*MACRO\s+(\S+)", line)
        if m:
            cur = m.group(1)
        m = re.match(r"\s*SIZE\s+([0-9.]+)\s+BY\s+([0-9.]+)", line)
        if m and cur:
            sizes[cur] = (float(m.group(1)), float(m.group(2)))
            cur = None
    return sizes


def read_memories(path):
    """syn_50_memories.rpt -> [(instance, cell)].  Falls back to a synthesised
    list if the report is absent, so the floorplan can be generated before the
    run that produces it."""
    out = []
    if path and os.path.exists(path):
        for line in open(path, encoding="utf-8", errors="replace"):
            m = re.match(r"\s+(\S+)\s+(SRAM2P_\S+)\s*$", line)
            if m:
                out.append((m.group(1), m.group(2)))
    return out


def classify(inst, cell):
    """(node, group) for one macro instance.

    node comes from the instance path.  Genus ungroups, so node 2 appears both
    as 'u_core_node_2_...' and inside 'u_core_node_2/...'; match the number,
    not the punctuation.  group splits the readout memories from the FFT
    feedback stores -- see the header."""
    node = 2 if re.search(r"node_2", inst) else 1
    group = "backend" if re.search(r"8192X(16|28)", cell) else "fft"
    return node, group


def shelf_pack(items, strip_w, gap):
    """Bottom-up shelf packing.  items = [(key, w, h)], already in the order
    you want them stacked.  Returns [(key, x, y, w, h)] and the total height.

    Deliberately simple: this is a floorplan, not a bin-packing contest, and a
    layout you can read and predict beats one that is 3% denser."""
    placed, x, y, shelf_h = [], 0.0, 0.0, 0.0
    for key, w, h in items:
        if x > 0 and x + w > strip_w:          # no room on this shelf
            y += shelf_h + gap
            x, shelf_h = 0.0, 0.0
        if w > strip_w:
            raise ValueError("macro %s is %.1f um wide, strip is %.1f um"
                             % (key, w, strip_w))
        placed.append((key, x, y, w, h))
        x += w + gap
        shelf_h = max(shelf_h, h)
    return placed, y + shelf_h


def verify(placed, core_w, core_h, gap, label):
    """Every check that turns a 20-minute Innovus failure into a 0.1-second
    one.  Returns a list of problems; empty means the floorplan is sound."""
    bad = []
    for key, x, y, w, h in placed:
        if x < -1e-6 or y < -1e-6 or x + w > core_w + 1e-6 or y + h > core_h + 1e-6:
            bad.append("%s: %s at (%.2f,%.2f) %.2fx%.2f falls outside the "
                       "%.0fx%.0f core" % (label, key, x, y, w, h, core_w, core_h))
        if abs(x / SITE_W - round(x / SITE_W)) > 1e-6:
            bad.append("%s: %s x=%.4f is not on the %.2f um site grid"
                       % (label, key, x, SITE_W))
        if abs(y / ROW_H - round(y / ROW_H)) > 1e-6:
            bad.append("%s: %s y=%.4f is not on the %.2f um row pitch -- the "
                       "standard-cell rows beside it will not line up"
                       % (label, key, y, ROW_H))
    for i in range(len(placed)):
        k1, x1, y1, w1, h1 = placed[i]
        for j in range(i + 1, len(placed)):
            k2, x2, y2, w2, h2 = placed[j]
            ox = min(x1 + w1, x2 + w2) - max(x1, x2)
            oy = min(y1 + h1, y2 + h2) - max(y1, y2)
            if ox > 1e-6 and oy > 1e-6:
                bad.append("%s: %s and %s OVERLAP by %.2f x %.2f um"
                           % (label, k1, k2, ox, oy))
            elif ox > -gap + 1e-6 and oy > -gap + 1e-6 and ox > 1e-6:
                pass
    return bad


def ascii_map(rows, core_w, core_h, cols=78, lines=34):
    """A picture, in the terminal, before you spend two hours in Innovus."""
    grid = [[" "] * cols for _ in range(lines)]
    for key, x, y, w, h, ch in rows:
        c0 = int(x / core_w * cols)
        c1 = max(c0 + 1, int((x + w) / core_w * cols))
        r0 = int((core_h - y - h) / core_h * lines)
        r1 = max(r0 + 1, int((core_h - y) / core_h * lines))
        for r in range(max(0, r0), min(lines, r1)):
            for c in range(max(0, c0), min(cols, c1)):
                grid[r][c] = ch
    out = ["    +" + "-" * cols + "+"]
    for r in range(lines):
        out.append("    |" + "".join(grid[r]) + "|")
    out.append("    +" + "-" * cols + "+")
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lef", default="sram_macros/lef/sram_macros.lef")
    ap.add_argument("--memories", default="asic/syn/rpt/syn_50_memories.rpt")
    ap.add_argument("--std-area", type=float, default=975892.0,
                    help="standard-cell area um2 (syn_21_gates.rpt, "
                         "slow_vdd1v0 row)")
    ap.add_argument("--std-util", type=float, default=0.68,
                    help="target utilisation for the standard-cell region")
    ap.add_argument("--strip", type=float, default=0.0,
                    help="width of each node's macro strip, um.  0 = sweep and "
                         "pick the width that gives the smallest core.")
    ap.add_argument("--aspect", type=float, nargs=2, default=[0.80, 1.25],
                    metavar=("MIN", "MAX"),
                    help="acceptable core width/height.  Minimising area alone "
                         "hands you a 4148 x 1098 sliver: technically the "
                         "smallest die and useless as a chip -- the power ring "
                         "grows with the perimeter, the clock tree has to reach "
                         "across four millimetres, and no package wants that "
                         "shape.  Constrain the ratio, then minimise inside it.")
    ap.add_argument("--min-spine", type=float, default=420.0,
                    help="narrowest acceptable central standard-cell spine.  "
                         "The FFT butterflies and the CMULT3 multipliers have "
                         "to live somewhere contiguous; a 200 um slot between "
                         "two macro walls is not somewhere.")
    ap.add_argument("--gap", type=float, default=20.0,
                    help="channel between macros, um.  Must clear the 6 um "
                         "place halo and the 3 um route halo on both sides.")
    ap.add_argument("--margin", type=float, default=20.0)
    ap.add_argument("--out", default="asic/pnr/macro_place.tcl")
    a = ap.parse_args()

    sizes = read_lef_sizes(a.lef)
    if not sizes:
        print("  no MACRO/SIZE found in %s" % a.lef); return 1
    mems = read_memories(a.memories)

    #  Per-node macro inventory.  Taken from the memory report when it exists;
    #  otherwise from the manifest, which is fixed by the RTL.
    if mems:
        inv = {}
        for inst, cell in mems:
            node, group = classify(inst, cell)
            inv.setdefault((node, group), []).append(cell)
        src = "%s (%d instances)" % (a.memories, len(mems))
    else:
        per_node = {"backend": ["SRAM2P_8192X16"] * 9 + ["SRAM2P_8192X28"],
                    "fft": ["SRAM2P_4096X21"] * 2 + ["SRAM2P_2048X21"] * 2 +
                           ["SRAM2P_1024X21"] * 2 + ["SRAM2P_512X21"] * 2 +
                           ["SRAM2P_256X21"] * 2}
        inv = {(n, g): list(v) for n in (1, 2) for g, v in per_node.items()}
        src = "the fixed manifest (memory report not found)"

    print("=" * 78)
    print(" HE-MCWSS macro floorplan")
    print("=" * 78)
    print("  macro inventory from : %s" % src)
    for (node, group) in sorted(inv):
        cs = inv[(node, group)]
        print("    node %d  %-8s %2d macros : %s"
              % (node, group, len(cs),
                 ", ".join("%dx%s" % (cs.count(c), c) for c in sorted(set(cs)))))

    macro_area = sum(sizes[c][0] * sizes[c][1]
                     for v in inv.values() for c in v)

    #  ---- pack one node's strip -------------------------------------------
    #  Back end first so it lands at the BOTTOM (outer, away from the
    #  datapath); FFT delay lines last so they finish at the TOP, against the
    #  central spine where the butterflies go.  Within each group, tallest
    #  first, which is what makes shelf packing behave.
    def order(node):
        items = []
        for group in ("backend", "fft"):
            cells = sorted(inv.get((node, group), []),
                           key=lambda c: (-sizes[c][1], -sizes[c][0], c))
            for k, c in enumerate(cells):
                w, h = sizes[c]
                items.append(("%s#%d" % (c, k), w, h, group))
        return items

    n1 = order(1)
    group_of = {k: g for k, w, h, g in n1}
    items = [(k, w, h) for k, w, h, g in n1]
    widest = max(w for k, w, h in items)

    def geometry(strip):
        """Core size for one candidate strip width.  A WIDER strip packs the
        macros in fewer shelves, so the core gets shorter and the spine gets
        narrower; a narrower strip does the opposite.  Somewhere in between is
        the smallest die, and the smallest die is the one with the shortest
        wires -- which, on a design whose critical path lost 1.5 ns to load, is
        the whole point."""
        placed, strip_h = shelf_pack(items, strip, a.gap)
        core_h = snap(strip_h + 2 * a.margin, ROW_H)
        #  Leftovers inside the strip are real standard-cell area, but they are
        #  narrow and fragmented -- count half.
        sliver = sum((strip - w) * h for _, x, y, w, h in placed) * 0.5 * 2
        need = a.std_area / a.std_util
        spine = max(a.min_spine, (need - sliver) / core_h)
        core_w = snap(2 * (strip + a.margin) + spine, SITE_W)
        return placed, core_w, core_h, spine, core_w * core_h

    if a.strip > 0:
        placed1, core_w, core_h, spine, _ = geometry(a.strip)
        strip = a.strip
    else:
        best, best_any = None, None
        lo = int(widest + a.gap)
        amin, amax = a.aspect
        for cand in range(lo, 2001, 2):
            try:
                g = geometry(float(cand))
            except ValueError:
                continue
            if best_any is None or g[4] < best_any[1][4]:
                best_any = (float(cand), g)
            ratio = g[1] / g[2]
            if amin <= ratio <= amax:
                if best is None or g[4] < best[1][4]:
                    best = (float(cand), g)
        if best is None:
            print("  no strip width gives an aspect ratio in [%.2f, %.2f]."
                  % (amin, amax))
            if best_any:
                print("  closest by area alone: strip %.0f um -> %.0f x %.0f "
                      "(ratio %.2f).  Widen --aspect or raise --std-util."
                      % (best_any[0], best_any[1][1], best_any[1][2],
                         best_any[1][1] / best_any[1][2]))
            return 1
        strip, (placed1, core_w, core_h, spine, _) = best
        print()
        print("  strip width swept %d..2000 um in 2 um steps." % lo)
        print("  smallest core with aspect ratio in [%.2f, %.2f]: strip %.0f um"
              % (amin, amax, strip))
    a.strip = strip

    #  ---- absolute coordinates, both nodes --------------------------------
    #  node 1 hugs the left edge, node 2 the right, mirrored.  Mirroring is
    #  done by reflecting x, and the orientation follows (MY), so the macro
    #  pins face the spine on both sides instead of the die edge.
    rows, tcl = [], []
    for node in (1, 2):
        for key, x, y, w, h in placed1:
            gx = snap(a.margin + x, SITE_W) if node == 1 else \
                 snap(core_w - a.margin - x - w, SITE_W)
            gy = snap(a.margin + y, ROW_H)
            orient = "R0" if node == 1 else "MY"
            ch = ("#" if group_of[key] == "backend" else "*") if node == 1 \
                 else ("=" if group_of[key] == "backend" else "+")
            rows.append((key, gx, gy, w, h, ch))
            tcl.append((node, group_of[key], key.split("#")[0], gx, gy, orient))

    bad = verify([(k + "/n1", x, y, w, h) for k, x, y, w, h, c in rows[:len(placed1)]],
                 core_w, core_h, a.gap, "node1")
    bad += verify([(k + "/n2", x, y, w, h) for k, x, y, w, h, c in rows[len(placed1):]],
                  core_w, core_h, a.gap, "node2")

    core_area = core_w * core_h
    std_region = core_area - macro_area

    print()
    print("  core            %8.1f x %8.1f um   = %6.3f mm2"
          % (core_w, core_h, core_area / 1e6))
    print("  macros          %8.1f um2  = %5.1f%% of the core"
          % (macro_area, 100 * macro_area / core_area))
    print("  left for cells  %8.1f um2  -> %5.1f%% utilisation for %.0f um2"
          % (std_region, 100 * a.std_area / std_region, a.std_area))
    print("  strip %.0f um per node, %.0f um central spine, %.0f um channels"
          % (a.strip, spine, a.gap))
    print()
    print("  # node 1 back end   * node 1 FFT delay lines")
    print("  = node 2 back end   + node 2 FFT delay lines")
    print(ascii_map(rows, core_w, core_h))
    print()

    if bad:
        print("  %d PROBLEM(S):" % len(bad))
        for b in bad:
            print("     " + b)
        return 1
    print("  checks: no overlaps, all inside the core, all origins on the")
    print("          %.2f um site grid and the %.2f um row pitch." % (SITE_W, ROW_H))

    # ---- emit the Innovus script ------------------------------------------
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    with open(a.out, "w") as f:
        f.write("""# ============================================================================
#  macro_place.tcl -- GENERATED by asic/scripts/gen_floorplan.py.  Do not edit
#  by hand; edit the generator and re-run it, so the overlap and grid checks
#  run again.
#
#  Sourced by asic/pnr/run_innovus.tcl in place of `place_design
#  -concurrent_macros`, which is a lottery on a design that is 75.5%% hard
#  macro by area.
#
#  Instances are matched by PATTERN, never by the exact hierarchical name:
#  Genus ungroups differently between runs and retiming renames registers, but
#  it does not rename or move macros, and it does not move them between nodes.
#  Within a group the instances are sorted by name and assigned slots in that
#  order, so the same netlist always gets the same floorplan.
# ============================================================================

set FP_CORE_W %.1f
set FP_CORE_H %.1f
set FP_MARGIN %.1f

#  Two spellings, because -core_size is not universal across Innovus releases
#  and finding that out interactively costs a session.  The die margin is the
#  same 20 um the power ring needs; do not shrink it to make a number look
#  better.
set fp_made 0
foreach fp_cmd [list \\
        "create_floorplan -site $SITE_NAME -core_size [list $FP_CORE_W $FP_CORE_H] -core_to_left $FP_MARGIN -core_to_bottom $FP_MARGIN -core_to_right $FP_MARGIN -core_to_top $FP_MARGIN" \\
        "create_floorplan -site $SITE_NAME -core_size [list $FP_CORE_W $FP_CORE_H $FP_MARGIN $FP_MARGIN $FP_MARGIN $FP_MARGIN]" \\
        "floorPlan -site $SITE_NAME -s $FP_CORE_W $FP_CORE_H $FP_MARGIN $FP_MARGIN $FP_MARGIN $FP_MARGIN"] {
    if {![catch {uplevel #0 $fp_cmd} fp_m]} { set fp_made 1 ; break }
    puts "  (create_floorplan: $fp_cmd -> $fp_m)"
}
if {!$fp_made} { error "no create_floorplan spelling was accepted" }
puts "  floorplan: $FP_CORE_W x $FP_CORE_H um core, $FP_MARGIN um margin"

#  Bucket every hard block by node and by role.
array unset FP_BUCKET
foreach i [fp_macro_insts] {
    set n [get_db $i .name]
    set c [get_db $i .base_cell.name]
    set node  [expr {[regexp {node_2} $n] ? 2 : 1}]
    set group [expr {[regexp {8192X(16|28)} $c] ? "backend" : "fft"}]
    lappend FP_BUCKET($node,$group,$c) $n
}

#  slot table: node group cell x y orient
set FP_SLOTS {
""" % (core_w, core_h, a.margin))
        for node, group, cell, x, y, orient in tcl:
            f.write("    {%d %s %s %.2f %.2f %s}\n"
                    % (node, group, cell, x, y, orient))
        f.write("""}

array unset FP_USED
set fp_done 0 ; set fp_missing {}
foreach slot $FP_SLOTS {
    lassign $slot node group cell x y orient
    set key "$node,$group,$cell"
    if {![info exists FP_BUCKET($key)]} { lappend fp_missing $key ; continue }
    if {![info exists FP_USED($key)]} {
        set FP_BUCKET($key) [lsort $FP_BUCKET($key)]
        set FP_USED($key) 0
    }
    set idx $FP_USED($key)
    if {$idx >= [llength $FP_BUCKET($key)]} { lappend fp_missing "$key (slot $idx)" ; continue }
    set inst [lindex $FP_BUCKET($key) $idx]
    incr FP_USED($key)
    place_inst $inst $x $y $orient -fixed
    incr fp_done
}

puts ""
puts "  macro floorplan: $fp_done macro(s) placed and fixed"
if {[llength $fp_missing]} {
    puts "  *** [llength $fp_missing] slot(s) had no matching instance:"
    foreach m $fp_missing { puts "        $m" }
    puts "  *** The netlist does not match what the floorplan was generated"
    puts "  *** from.  Re-run asic/scripts/gen_floorplan.py against this"
    puts "  *** run's syn_50_memories.rpt before going further."
    error "floorplan does not match the netlist"
}

#  Anything the table did not cover would be left floating, which Innovus will
#  happily place in the middle of the datapath.  Catch it here.
set fp_loose {}
foreach i [fp_macro_insts] {
    if {[get_db $i .place_status] ni {fixed placed_fixed}} {
        lappend fp_loose [get_db $i .name]
    }
}
if {[llength $fp_loose]} {
    puts "  *** [llength $fp_loose] hard block(s) are NOT fixed:"
    foreach m $fp_loose { puts "        $m" }
    error "unplaced hard blocks"
}
puts "  every hard block is fixed."
""")
    print()
    print("  wrote %s" % a.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
