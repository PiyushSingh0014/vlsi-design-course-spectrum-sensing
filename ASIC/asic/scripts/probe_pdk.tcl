# =============================================================================
#  probe_pdk.tcl -- ASK THE LIBRARY, DO NOT GUESS.
#
#      genus -f asic/scripts/probe_pdk.tcl
#
#  Every flow script in asic/ depends on a handful of cell names -- filler,
#  tie-high/low, clock gate, well tap.  Those names are NOT standard across
#  gsclib045 releases, and a wrong one fails late and confusingly: filler
#  insertion silently does nothing, or Innovus reports base cells missing at
#  the very end of a two-hour route.
#
#  This prints what your install actually has, formatted so you can paste it
#  straight back into asic/setup/lib_setup.tcl.
# =============================================================================
source [file join [file dirname [info script]] .. setup lib_setup.tcl]

read_libs $LIB_SLOW

proc show {title pattern} {
    puts "\n---- $title ----"
    set found {}
    foreach c [get_db base_cells -if {.name == $pattern}] {
        lappend found [get_db $c .name]
    }
    if {[llength $found] == 0} {
        # fall back to a filtered walk
        foreach c [get_db base_cells] {
            set n [get_db $c .name]
            if {[string match -nocase $pattern $n]} { lappend found $n }
        }
    }
    if {[llength $found] == 0} {
        puts "   (nothing matched $pattern)"
    } else {
        puts "   [join [lsort -unique $found] "\n   "]"
    }
    return [lsort -unique $found]
}

puts "\n================================================================"
puts " LIBRARY: $LIB_SLOW"
puts " cells  : [llength [get_db base_cells]]"
puts "================================================================"

set fill  [show "FILLER"            "*FILL*"]
set tiehi [show "TIE HIGH"          "*TIEH*"]
set tielo [show "TIE LOW"           "*TIEL*"]
#  gsclib045 names its integrated clock gates TLATNCA* / TLATNTSCA*, NOT
#  CLKGATE*.  Every published gsclib045 script that says CLKGATE_X1 was written
#  against a different library.  Search all three spellings.
set cg    [show "CLOCK GATING TLATN" "TLATN*"]
set cg2   [show "CLOCK GATING (alt)" "*CLKGAT*"]
set cg3   [show "CLOCK GATING (alt)" "*ICG*"]
set tap   [show "WELL TAP"          "*TAP*"]
set cap   [show "END CAP"           "*CAP*"]
set dly   [show "DELAY (hold fixing)" "*DEL*"]

puts "\n---- cells flagged as clock gating integrated ----"
foreach c [get_db base_cells] {
    if {[get_db $c .is_integrated_clock_gating_cell]} {
        puts "   [get_db $c .name]"
    }
}

puts "\n================================================================"
puts " PASTE INTO asic/setup/lib_setup.tcl"
puts "================================================================"
puts "set FILLER_CELLS   \{[lsort -decreasing $fill]\}"
puts "set TIEHI_CELL     [lindex $tiehi 0]"
puts "set TIELO_CELL     [lindex $tielo 0]"
puts "set CLKGATE_CELLS  \{[concat $cg $cg2 $cg3]\}"
puts "set WELLTAP_CELL   [lindex $tap 0]"
puts "set ENDCAP_CELL    [lindex $cap 0]"
puts "================================================================\n"
puts " Filler order MATTERS: widest first, so Innovus fills big gaps with one"
puts " cell instead of a hundred FILL1s."
exit
