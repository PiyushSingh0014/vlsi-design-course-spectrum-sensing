# =============================================================================
#  mmmc_syn.tcl -- multi-mode multi-corner, built from what you ACTUALLY have.
#
#  ONE MODE, TWO CORNERS.
#      AV_slow   slow_vdd1v0   0.9 V 125 C   -> signs off SETUP
#      AV_fast   fast_vdd1v0   1.1 V   0 C   -> signs off HOLD
#
#  Two, not three, because there is no typical library in your kit.  That is
#  fine for timing -- setup and hold are the corners that matter and you have
#  both -- but it has one consequence you must not paper over:
#
#      THERE IS NO "TYPICAL" POWER NUMBER TO QUOTE.
#  Power at 0.9 V / 125 C overstates leakage and understates dynamic (P ~ V^2,
#  and 0.9^2 / 1.1^2 = 0.67).  Power at 1.1 V / 0 C does the opposite.  So
#  report_all.tcl reports BOTH and labels them, and the summary says which is
#  which.  Inventing a typical corner by averaging them is not a thing.
#
#  RC CORNERS.  With no valid cap table (see lib_setup.tcl -- the supplied one
#  is TSMC 28 nm), these are declared WITHOUT a -cap_table so Innovus falls back
#  to LEF-geometry estimation.  Add -cap_table $CAP_TABLE to both once you have
#  gpdk045.capTbl, or switch to QRC, which is better for post-route signoff.
# =============================================================================
source [file join [file dirname [info script]] .. setup lib_setup.tcl]

create_library_set -name LS_slow -timing [concat [list $LIB_SLOW] $SRAM_LIB_SLOW]
create_library_set -name LS_fast -timing [concat [list $LIB_FAST] $SRAM_LIB_FAST]

# =============================================================================
#  THE SAME MMMC COMMANDS ARE SPELLED DIFFERENTLY IN THE TWO TOOLS, AND THIS
#  FILE IS READ BY BOTH.
#
#                       Genus / Innovus Stylus        native Innovus
#    rc corner temp     -temperature                  -T
#    rc corner QRC      -qrc_tech                     -qx_tech_file
#    delay corner libs  -timing_condition <TC>        -library_set <LS>
#                       (TC built by create_timing_condition)
#
#  Hard-coding either one guarantees a dead run in the other tool.  gx_try takes
#  a list of complete candidate commands, runs them in order, and stops at the
#  first that the tool accepts.  If none works it reports EVERY failure, which is
#  what you actually need to see -- a silent fallback here would leave a corner
#  undefined and every timing number after it meaningless.
# =============================================================================
proc gx_try {label args} {
    set msgs {}
    set i 0
    foreach cmd $args {
        if {![catch {eval $cmd} m]} {
            if {$i > 0} { puts "  ($label: accepted spelling #[expr {$i + 1}])" }
            return $i
        }
        lappend msgs "      \[[expr {$i + 1}]\] $cmd\n          -> $m"
        incr i
    }
    error "$label failed; tried [llength $args] spelling(s):\n[join $msgs \n]"
}

#  RC corners.  The old -preRoute_res / -preRoute_cap / -postRoute_res /
#  -postRoute_cap arguments were all 1.0, i.e. no derating at all, so they are
#  gone rather than translated.
proc gx_rc_corner {name temp {captbl ""} {qrc ""}} {
    set sty [list create_rc_corner -name $name -temperature $temp]
    set nat [list create_rc_corner -name $name -T           $temp]
    if {$captbl ne ""} {
        lappend sty -cap_table    $captbl
        lappend nat -cap_table    $captbl
    } elseif {$qrc ne ""} {
        lappend sty -qrc_tech     $qrc
        lappend nat -qx_tech_file $qrc
    }
    gx_try "create_rc_corner $name" $sty $nat
}

#  Delay corners.  Stylus does NOT take a library set directly -- it wants a
#  timing_condition object that wraps one:
#      Error : ... [TUI-64] [create_delay_corner]
#            : The argument in question is '-library_set'.
#      Error : Timing condition not specified for delay corner. [TIM-414]
#  So build the timing condition first (trying both the plural and singular
#  option spellings), then the delay corner; and keep the native Innovus form as
#  the last resort.
proc gx_delay_corner {name libset rc} {
    set tc "TC_${name}"
    set made_tc 0
    if {[llength [info commands create_timing_condition]]} {
        if {![catch {gx_try "create_timing_condition $tc" \
                 [list create_timing_condition -name $tc -library_sets [list $libset]] \
                 [list create_timing_condition -name $tc -library_set  $libset]} m]} {
            set made_tc 1
        } else {
            puts "  (create_timing_condition declined: $m)"
        }
    }
    set cands {}
    if {$made_tc} {
        lappend cands [list create_delay_corner -name $name \
                            -timing_condition $tc -rc_corner $rc]
    }
    lappend cands [list create_delay_corner -name $name \
                        -library_set $libset -rc_corner $rc]
    gx_try "create_delay_corner $name" {*}$cands
}

# -----------------------------------------------------------------------------
#  RC corners.  THIS BLOCK WENT MISSING IN AN EDIT AND COST A RUN: without it
#  the delay corners reference an rc_corner that was never built, and Genus says
#      Error : A required object parameter could not be found. [TUI-61]
#            : An object of type 'rc_corner' named 'RC_worst' could not be found.
#  which reads like a spelling problem and is not one.  check_tcl.py now
#  cross-checks that every corner a delay corner names is actually created.
# -----------------------------------------------------------------------------
if {$CAP_TABLE ne "" && [file exists $CAP_TABLE]} {
    puts "  RC: cap table $CAP_TABLE"
    gx_rc_corner RC_worst 125 $CAP_TABLE
    gx_rc_corner RC_best    0 $CAP_TABLE
    set ::RC_QUALIFIED 1
} elseif {$QRC_TECH ne "" && [file exists $QRC_TECH]} {
    puts "  RC: QRC tech file $QRC_TECH"
    gx_rc_corner RC_worst 125 "" $QRC_TECH
    gx_rc_corner RC_best    0 "" $QRC_TECH
    set ::RC_QUALIFIED 1
} else {
    puts "  *** RC: NO extraction file.  LEF-geometry estimation only."
    puts "  *** Post-route timing from this run is UNQUALIFIED -- see"
    puts "  *** asic/docs/PDK_FINDINGS.md before quoting any of it."
    gx_rc_corner RC_worst 125
    gx_rc_corner RC_best    0
    set ::RC_QUALIFIED 0
}

#  Prove they exist before anything tries to use them, so a missing corner is
#  named here rather than three commands later as a type error.
foreach _rc {RC_worst RC_best} {
    if {[catch {set _o [get_db rc_corners -if ".name == $_rc"]}] || ![llength $_o]} {
        error "rc_corner $_rc was not created -- the RC block above did not run"
    }
}
unset -nocomplain _rc _o
puts "  rc corners: RC_worst, RC_best"

gx_delay_corner DC_slow LS_slow RC_worst
gx_delay_corner DC_fast LS_fast RC_best

create_constraint_mode -name CM_func -sdc_files [list $ASIC/syn/constraints.sdc]

create_analysis_view -name AV_slow -constraint_mode CM_func -delay_corner DC_slow
create_analysis_view -name AV_fast -constraint_mode CM_func -delay_corner DC_fast

set_analysis_view -setup {AV_slow} -hold {AV_fast}
