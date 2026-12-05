# =============================================================================
#  streamout.tcl -- the layout leaves Innovus as GDSII.
#
#  READ THIS BEFORE YOU QUOTE THE GDS AS A RESULT.
#
#  A GDSII is only as complete as the cell layout you merge into it.  Innovus
#  knows where every cell sits and how every wire runs, but it does not know
#  what is INSIDE a NAND2X2 -- that comes from the library's own GDS.  Your
#  cadence_files/ has the .lib and the .lef and no .gds at all, so unless the
#  library GDS is found on the install, what streams out is:
#
#      REAL : the die outline, the floorplan, all 40 macro placements, every
#             standard-cell placement, the power grid, and all routing on
#             Metal1..Metal11.  The die picture is a true picture.
#      ABSTRACT : the insides of the standard cells and of the SRAMs.  The
#             SRAM GDS in sram_macros/gds/ is a 31 kB placeholder written by
#             gen_sram_macros.py -- an outline and pins, not bitcells.
#
#  That is a perfectly good result for a design study, and it is NOT a
#  manufacturable database.  Say which one you have in the chapter.  This
#  script prints the distinction at the end of every run so it cannot be
#  forgotten.
#
#  THE LAYER MAP.  It says which GDS layer number and datatype each LEF layer
#  becomes.  A wrong map gives you a GDS that opens fine in Virtuoso, looks
#  plausible, and fails DRC in ways that make no sense because your Metal3 is
#  being read as somebody's implant layer.  If no map is found, Innovus falls
#  back to the LEF's own layer numbering -- self-consistent, viewable, and not
#  aligned to any foundry's numbering.  Fine for a picture; not for a tapeout.
# =============================================================================
file mkdir asic/signoff/out

# ---- find a layer map, do not guess one -------------------------------------
#  lib_setup.tcl resolves GDS_MAP and STD_GDS from the GPDK045 kit and blanks
#  them if the path is wrong, so an existing value here is already checked.
if {![info exists GDS_MAP]} { set GDS_MAP "" }
foreach _cand [concat [list $GDS_MAP] \
        [list $PDK_HOME/gds2_gpdk045.map $PDK_HOME/gpdk045.map \
              $PDK_HOME/streamOut.map $PDK_HOME/gds2.map] \
        [glob -nocomplain $PDK_HOME/*.map] \
        [glob -nocomplain $PDK_HOME/../*.map]] {
    if {[file exists $_cand]} { set GDS_MAP $_cand ; break }
}
unset -nocomplain _cand

# ---- find cell layout to merge ----------------------------------------------
#  Anything we have: the library GDS if it is on the install, and the SRAM
#  placeholder.  Merging more is always better than merging less.
set MERGE_GDS {}
if {![info exists STD_GDS]} { set STD_GDS "" }
foreach _g [concat \
        [list $STD_GDS] \
        [glob -nocomplain $SRAM_HOME/gds/*.gds $SRAM_HOME/gds/*.gds.gz] \
        [glob -nocomplain $PDK_HOME/*.gds $PDK_HOME/*.gds.gz] \
        [glob -nocomplain $PDK_HOME/gds/*.gds $PDK_HOME/gds/*.gds.gz]] {
    if {[file exists $_g]} { lappend MERGE_GDS $_g }
}
unset -nocomplain _g

puts ""
puts "  ---- streamout ----"
if {$GDS_MAP ne ""} {
    puts "  layer map : $GDS_MAP"
} else {
    puts "  layer map : NONE FOUND -- falling back to LEF layer numbering."
    puts "              Look for one before any DRC run:"
    puts "                find /home/install -iname '*.map' 2>/dev/null | grep -i gds"
}
if {[llength $MERGE_GDS]} {
    foreach _m $MERGE_GDS { puts "  merging   : $_m" }
} else {
    puts "  merging   : nothing -- every cell will be an empty outline."
}

# ---- stream ------------------------------------------------------------------
#  Built as a string so the optional flags can be left out cleanly, and tried
#  with a plain fallback: losing the whole streamout to one flag this release
#  spells differently, after a four-hour place-and-route, would be absurd.
set _cmd "write_stream asic/signoff/out/${DESIGN}.gds"
append _cmd " -lib_name $DESIGN -structure_name $DESIGN"
append _cmd " -mode ALL -unit 1000 -output_macros -uniquify_cell_names"
if {$GDS_MAP ne ""}        { append _cmd " -map_file $GDS_MAP" }
if {[llength $MERGE_GDS]}  { append _cmd " -merge [list $MERGE_GDS]" }

set _ok 0
foreach _try [list $_cmd \
        "write_stream asic/signoff/out/${DESIGN}.gds -mode ALL -unit 1000 -output_macros" \
        "write_stream asic/signoff/out/${DESIGN}.gds"] {
    if {![catch {uplevel #0 $_try} _m]} { set _ok 1 ; break }
    puts "  (write_stream rejected: $_m)"
}
if {$_ok} {
    set _sz 0
    catch { set _sz [file size asic/signoff/out/${DESIGN}.gds] }
    puts [format "  GDSII     : asic/signoff/out/%s.gds  (%.1f MB)" \
              $DESIGN [expr {$_sz / 1048576.0}]]
    if {$_sz < 100000} {
        puts "  !! That is very small for a 4 mm2 die.  Expect tens of MB once"
        puts "  !! routing is in it.  Check that this ran AFTER route_design."
    }
} else {
    puts "  *** write_stream failed entirely -- the routed database is still in"
    puts "  *** asic/pnr/out/${DESIGN}_routed.db and can be streamed by hand."
}
unset -nocomplain _cmd _try _m _ok _sz

# ---- LVS netlist -------------------------------------------------------------
#  It differs from the simulation netlist: physical-only cells (fillers, taps,
#  ties) must be present for LVS and must NOT be present for simulation.
#  Writing one file for both is a classic way to lose a day.
if {[catch {write_netlist asic/signoff/out/${DESIGN}_lvs.v \
                -top_module_first -include_pg_ports} _m]} {
    puts "  *** LVS netlist failed: $_m"
} else {
    puts "  LVS netlist: asic/signoff/out/${DESIGN}_lvs.v  (with PG pins)"
}
unset -nocomplain _m

puts ""
puts "  WHAT IS IN THIS GDS, so the chapter says the right thing:"
puts "    real     -- die outline, floorplan, 40 macro placements, every"
puts "                standard-cell placement, power grid, all routing"
if {![llength $MERGE_GDS] || $GDS_MAP eq ""} {
    puts "    abstract -- cell interiors (no library GDS merged) and the SRAM"
    puts "                bitcells (sram_macros/gds is a generated placeholder)"
    puts "    => a design-study database, not a manufacturable one.  Do not"
    puts "       present it as tapeout-ready."
}
puts ""
