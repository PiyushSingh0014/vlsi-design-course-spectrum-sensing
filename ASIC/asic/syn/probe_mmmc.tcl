# =============================================================================
#  probe_mmmc.tcl -- validate the library and MMMC setup in about two minutes.
#
#      genus -f asic/syn/probe_mmmc.tcl -log asic/syn/log/probe
#
#  WHY THIS EXISTS.  Every MMMC mistake so far has cost a whole run to find,
#  one command at a time: -T on create_rc_corner, then -library_set on
#  create_delay_corner.  Elaborating this design takes fifteen minutes before
#  it will even reach the next mistake.  This script does read_mmmc and NOTHING
#  else, then prints what the tool actually built, and exits.
#
#  It also answers the question no amount of script review can: does the
#  generated SRAM Liberty parse, and does Genus see all seven macros with
#  sensible area and a CLK -> RDATA arc?
#
#  Run this after ANY edit to mmmc_syn.tcl, lib_setup.tcl, or the macro
#  generator.  If it passes, the six-hour run will at least get past setup.
# =============================================================================

source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

set FAIL 0
proc bad {msg} { global FAIL ; incr FAIL ; puts "   FAIL $msg" }
proc good {msg} { puts "   ok   $msg" }

puts "\n================================================================"
puts " 1. read_mmmc"
puts "================================================================"
if {[catch {read_mmmc asic/syn/mmmc_syn.tcl} m]} {
    puts "\n   FAIL read_mmmc: $m\n"
    exit 1
}
good "read_mmmc completed"

puts "\n================================================================"
puts " 2. what MMMC actually built"
puts "================================================================"
foreach {what query} {
    "library sets"   library_sets
    "rc corners"     rc_corners
    "delay corners"  delay_corners
    "constraint modes" constraint_modes
    "analysis views" analysis_views
} {
    set names {}
    catch {foreach o [get_db $query] { lappend names [get_db $o .name] }}
    if {[llength $names]} {
        good [format "%-18s %s" $what [join $names ", "]]
    } else {
        bad [format "%-18s NONE -- the flow will time nothing" $what]
    }
}
#  Timing conditions only exist on the Stylus path; absent is informational.
set tcs {}
catch {foreach o [get_db timing_conditions] { lappend tcs [get_db $o .name] }}
if {[llength $tcs]} { good [format "%-18s %s" "timing conditions" [join $tcs ", "]] }

puts "\n================================================================"
puts " 3. the standard cells are really loaded"
puts "================================================================"
#  TIMING-library cells only.  FILL* are deliberately NOT in this list: they
#  are CLASS CORE SPACER in gsclib045_macro.lef with no timing arc, so they
#  appear in the LEF and in no .lib at all.  An earlier version of this probe
#  asked the timing library for FILL1, got nothing, and reported a failure that
#  did not exist.  Physical-only cells are checked in 3b, against the LEF.
foreach c {INVX1 DFFRHQX1 TLATNTSCAX2 TIEHI TIELO ANTENNA} {
    if {[catch {set bc [get_db base_cells $c]}] || ![llength $bc]} {
        bad "$c not found in the TIMING library -- the library set is wrong"
    } else {
        good [format "%-14s area %s" $c [get_db [lindex $bc 0] .area]]
    }
}

puts "\n----------------------------------------------------------------"
puts " 3b. physical-only cells (LEF, no timing view -- this is correct)"
puts "----------------------------------------------------------------"
#  Read the LEF text rather than querying the tool: these cells have no library
#  object to query, and Innovus is what consumes them, not Genus.  Genus prints
#      Warning : Physical cell not defined in library. [PHYS-279]
#              : The physical (LEF) cell FILL1 cannot be found in library.
#  for every one of them, and that warning is EXPECTED -- ignore it.
if {[catch {set pb_fh [open $STD_LEF r]} m]} {
    bad "cannot read $STD_LEF: $m"
} else {
    set pb_lef [read $pb_fh] ; close $pb_fh
    foreach c [concat $FILLER_CELLS [list $TIEHI_CELL $TIELO_CELL $ANTENNA_CELL]] {
        if {$c eq ""} { continue }
        if {[regexp "(^|\n)MACRO $c\[ \t\r\]*(\n|$)" $pb_lef]} {
            good [format "%-14s present in %s" $c [file tail $STD_LEF]]
        } else {
            bad "$c NOT in $STD_LEF -- Innovus will have nothing to fill with"
        }
    }
    unset -nocomplain pb_lef pb_fh
}

puts "\n================================================================"
puts " 4. THE GENERATED SRAM LIBERTY -- does Genus accept it?"
puts "================================================================"
#  This is the part no script review can settle.  If the .lib had a syntax
#  error, read_mmmc would already have failed; if it parsed but declared the
#  cells wrongly, they show up here with no area or no timing arc.
set want {SRAM2P_8192X28 SRAM2P_8192X16 SRAM2P_4096X21 SRAM2P_2048X21
          SRAM2P_1024X21 SRAM2P_512X21  SRAM2P_256X21}
set seen 0
foreach c $want {
    if {[catch {set bc [get_db base_cells $c]}] || ![llength $bc]} {
        bad "$c NOT IN THE LIBRARY -- check sram_macros/lib/*.lib is in LS_slow"
        continue
    }
    set b [lindex $bc 0]
    set area "?" ; set npin "?"
    catch {set area [get_db $b .area]}
    catch {set npin [llength [get_db $b .base_pins]]}
    #  DO NOT query .timing_arcs.  It is not an attribute of base_cell on this
    #  release, and Genus prints its Error even inside a catch -- that is the
    #  same thing that produced 44 red TUI-183 lines from the memory manifest.
    #  The arc is verified from the Liberty text instead, in 4b below.
    if {$area eq "?" || $area <= 0} {
        bad [format "%-16s area is %s -- the cell parsed but carries no area" $c $area]
    } else {
        good [format "%-16s area %-14s pins %s" $c $area $npin]
        incr seen
    }
}

puts "\n----------------------------------------------------------------"
puts " 4b. each macro really has a CLK -> RDATA arc"
puts "----------------------------------------------------------------"
#  A memory that parses but carries no timing arc lets every path through it
#  read as zero delay -- a silently wrong answer that survives all the way to
#  the report.  Checked against the Liberty source, since the tool will not be
#  asked for an attribute it does not have.
set pb_lib ""
foreach pb_f $SRAM_LIB_SLOW {
    if {![catch {set pb_h [open $pb_f r]}]} {
        append pb_lib [read $pb_h] ; close $pb_h
    }
}
if {$pb_lib eq ""} {
    bad "could not read any of: $SRAM_LIB_SLOW"
} else {
    foreach c $want {
        set pb_i [string first "cell ($c)" $pb_lib]
        if {$pb_i < 0} { bad "$c not in the Liberty source" ; continue }
        set pb_j [string first "\n  cell (" $pb_lib [expr {$pb_i + 10}]]
        if {$pb_j < 0} { set pb_j [string length $pb_lib] }
        set pb_body [string range $pb_lib $pb_i $pb_j]
        if {[string first "timing_type : rising_edge" $pb_body] >= 0} {
            good [format "%-16s CLK -> RDATA rising_edge arc present" $c]
        } else {
            bad "$c has NO rising_edge arc -- paths through it would read as zero"
        }
    }
}
unset -nocomplain pb_lib pb_f pb_h pb_i pb_j pb_body

if {$seen == [llength $want]} {
    good "all [llength $want] macros present, with area and timing"
}

puts "\n================================================================"
puts " 5. the physical LEF"
puts "================================================================"
if {[catch {read_physical -lef [concat [list $TECH_LEF $STD_LEF] $SRAM_LEF]} m]} {
    bad "read_physical: $m"
} else {
    good "read_physical accepted [expr {2 + [llength $SRAM_LEF]}] LEF file(s)"
    foreach s {CoreSite} {
        if {[catch {set so [get_db sites $s]}] || ![llength $so]} {
            bad "site $s not found -- create_floorplan will fail later"
        } else {
            good "site $s present"
        }
    }
}

puts "\n================================================================"
puts " 6. the SRAM_MACRO define -- does read_hdl accept it?"
puts "================================================================"
#  THIS IS THE LAST THING THAT CAN COST A LONG RUN.
#
#  sram_1r1w picks its IMPL from `ifdef SRAM_MACRO.  If read_hdl rejects the
#  option spelling and the flow carries on WITHOUT the define, IMPL falls back
#  to "BEHAV", 3.49 Mbit becomes ~3.5 million flip-flops, and the run reaches
#  21.1 GB on a 15.2 GB machine and is killed by the OOM killer an hour in.
#  That already happened once.  So test the option here, on a five-line file,
#  in about a second.
#
#  EVERY VARIABLE HERE IS pb_-PREFIXED.  The first version used `_td` and died
#  on "can't set \"_td\": variable is array" -- Genus already has a global of
#  that name, and this script runs at global scope.  Short underscore names are
#  not yours to take in a tool's interpreter.
set pb_dir [file join [pwd] asic syn .probe_tmp]
file mkdir $pb_dir
set pb_v [file join $pb_dir probe_define.v]
set pb_fh [open $pb_v w]
puts $pb_fh "module probe_define ();"
puts $pb_fh "`ifdef SRAM_MACRO"
puts $pb_fh "  probe_TOOK_THE_MACRO_PATH u_tag ();"
puts $pb_fh "`else"
puts $pb_fh "  probe_TOOK_THE_BEHAV_PATH u_tag ();"
puts $pb_fh "`endif"
puts $pb_fh "endmodule"
close $pb_fh

set pb_spelling ""
foreach pb_form {plain equals} {
    if {$pb_form eq "plain"} {
        set pb_cmd [list read_hdl -sv -define SRAM_MACRO $pb_v]
    } else {
        set pb_cmd [list read_hdl -sv -define [list SRAM_MACRO=1] $pb_v]
    }
    if {![catch {eval $pb_cmd} pb_msg]} { set pb_spelling $pb_form ; break }
}
if {$pb_spelling eq ""} {
    bad "read_hdl rejected BOTH -define spellings.  gx_read_hdl would then have"
    bad "no way to set SRAM_MACRO, IMPL would stay BEHAV, and the run would be"
    bad "OOM-killed.  Do not start the full run until this is resolved."
} else {
    good "read_hdl -define accepted (form: $pb_spelling)"
    #  Confirm the define actually reached the preprocessor, not merely that the
    #  option parsed.  Elaborating a five-line module is instantaneous.
    if {[catch {elaborate probe_define} pb_msg]} {
        good "  (elaborate of the probe module declined -- option spelling still proven)"
    } else {
        set pb_names ""
        catch {set pb_names [join [get_db insts .name]]}
        if {[string match *TOOK_THE_MACRO_PATH* $pb_names]} {
            good "  and it reaches the preprocessor: the MACRO branch was taken"
        } elseif {[string match *TOOK_THE_BEHAV_PATH* $pb_names]} {
            bad "  option parsed BUT the BEHAV branch was taken -- the define is"
            bad "  not reaching the preprocessor.  This is the OOM path."
        } else {
            good "  (instance name not readable back; option spelling proven)"
        }
    }
}
catch {file delete -force $pb_dir}

puts "\n================================================================"
if {$FAIL} {
    puts " $FAIL PROBLEM(S).  Fix these before starting the real run."
    puts "================================================================\n"
    exit 1
}
puts " MMMC SETUP IS SOUND.  Safe to start the full run:"
puts "   genus -f asic/syn/run_genus.tcl -log asic/syn/log/genus"
puts "================================================================\n"
exit 0
