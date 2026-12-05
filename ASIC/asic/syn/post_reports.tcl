# =============================================================================
#  post_reports.tcl -- rebuild the WHOLE report set from the netlist that
#  synthesis already produced.  Minutes, not the 1 h 22 m the run took.
#
#      cd <repo root>
#      genus -f asic/syn/post_reports.tcl -log asic/syn/log/post_reports
#
#  WHY THIS EXISTS.
#
#  The 12 Sep 2026 run synthesised the design correctly and completely --
#  241,281 instances, 4.21 mm2, 864 integrated clock gates, a 56.8 MB netlist,
#  a 105.3 MB SDF and the full Innovus handoff -- and then produced no
#  reportable numbers, because the first command in the report block used an
#  Innovus-only option name and took the other eleven reports down with it.
#
#  Re-running synthesis to recover an area report would be an absurd price for
#  a misspelled option.  Everything the reports need is in the netlist: this
#  reads it back against the same libraries, the same corners and the same SDC,
#  and regenerates the set.
#
#  IT IS ALSO THE RIGHT TOOL FOR A SECOND JOB.  Once you retarget the clock,
#  you will want to know what THIS netlist does at a different period without
#  re-synthesising it.  Set PR_PERIOD below and you get exactly that -- the
#  netlist is fixed, only the constraint moves.
#
#  ONE HONEST CAVEAT, and it belongs in the chapter if you quote these numbers.
#  Genus re-derives its PLE wire estimate when it reads the netlist back, so
#  the slack here can differ from the in-flow number by a few tens of ps.  It
#  is the same netlist and the same corner; it is not bit-identical arithmetic.
#  If the two disagree by more than that, trust neither and say so.
# =============================================================================

source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

file mkdir asic/syn/rpt
file mkdir asic/syn/log

set_db information_level 7
set_db max_cpus_per_server 4
set_db super_thread_servers "localhost"

# -- which netlist ------------------------------------------------------------
#  The optimised one by default.  Point PR_NETLIST at ${DESIGN}_premap.v to
#  report the checkpoint instead -- that is the post-syn_map, pre-syn_opt
#  design, and comparing the two is a legitimate result in its own right.
if {![info exists PR_NETLIST]} {
    set PR_NETLIST asic/syn/out/${DESIGN}_syn.v
}
#  Report prefix.  Keep it 'syn' so the filenames match what the thesis text
#  refers to; change it if you are reporting the premap checkpoint so the two
#  sets do not overwrite each other.
if {![info exists PR_STAGE]}  { set PR_STAGE  syn }

if {![file exists $PR_NETLIST]} {
    puts ""
    puts "  ============================================================"
    puts "   NETLIST NOT FOUND: $PR_NETLIST"
    puts ""
    puts "   This script reports on a netlist that already exists.  It does"
    puts "   not synthesise.  If synthesis has not run yet:"
    puts "       genus -f asic/syn/run_genus.tcl"
    puts "  ============================================================"
    puts ""
    exit 1
}
if {[file size $PR_NETLIST] < 1000} {
    puts ""
    puts "  *** $PR_NETLIST is [file size $PR_NETLIST] bytes.  That is not a"
    puts "  *** netlist for a 241k-instance design -- it is a truncated write."
    puts "  *** Re-run synthesis rather than reporting on a fragment."
    puts ""
    exit 1
}
puts ""
puts "  post_reports: [file size $PR_NETLIST] bytes  $PR_NETLIST"

# -- libraries, corners, constraints -----------------------------------------
#  Same three lines as run_genus.tcl, in the same order, for the same reasons.
#  lp_insert_clock_gating before read_mmmc: the gates are already in the
#  netlist so nothing is inserted here, but report_clock_gating behaves
#  consistently either way and the cost of setting it is zero.
gx_set lp_insert_clock_gating true

read_mmmc asic/syn/mmmc_syn.tcl
read_physical -lef [concat [list $TECH_LEF $STD_LEF] $SRAM_LEF]

gx_set interconnect_mode ple
set _im ""
catch {set _im [get_db interconnect_mode]}
if {$_im ne "ple"} {
    puts ""
    puts "  *** interconnect_mode is '$_im', not 'ple'.  The timing you are"
    puts "  *** about to report would rest on a wireload model, which is not"
    puts "  *** what the synthesis run used.  The two would not be comparable."
    puts ""
    error "interconnect_mode did not take"
}
puts "  interconnect_mode: ple"
unset -nocomplain _im

# =============================================================================
#  READ THE NETLIST BACK.
#
#  Spellings differ across Genus releases and I am not going to burn another
#  run finding out which one this install takes.  Try them in order, report
#  which one worked, and stop with something actionable if none does.
# =============================================================================
proc pr_try {label args} {
    set last "nothing attempted"
    foreach c $args {
        if {![catch {uplevel #0 $c} m]} {
            puts "  $label: $c"
            return 1
        }
        set last $m
        puts "    ($c -> $m)"
    }
    puts ""
    puts "  *** $label failed.  Last error:"
    puts "  ***   $last"
    puts ""
    return 0
}

if {![pr_try "read netlist" \
        "read_netlist $PR_NETLIST" \
        "read_hdl -netlist $PR_NETLIST" \
        "read_hdl -v2001 $PR_NETLIST"]} {
    puts "  Every spelling of 'read this netlist back' was rejected.  Run"
    puts "      genus"
    puts "      help read_netlist"
    puts "  interactively, send me the usage text, and I will pin the exact"
    puts "  spelling rather than guessing at a fourth one."
    exit 1
}

if {![pr_try "link design" \
        "init_design -top $DESIGN" \
        "init_design" \
        "elaborate $DESIGN"]} {
    exit 1
}

#  PROVE THE MACROS LINKED.  If the SRAM .libs are not in the library set the
#  netlist still reads -- the SRAM2P_* instances just become unresolved black
#  boxes, the design loses 76.5% of its area and every number below is wrong
#  without anything in the log saying so.
set _nmacro 0
catch { set _nmacro [llength [get_db insts -if {.base_cell.name == SRAM2P_*}]] }
if {$_nmacro == 0} {
    puts ""
    puts "  *** NO SRAM2P_* instances found after linking."
    puts "  *** Either this netlist is the logic-only build, or the macro"
    puts "  *** .libs are missing from the library set in mmmc_syn.tcl.  The"
    puts "  *** area and timing below would be describing a different chip."
    puts ""
    error "SRAM macros did not link"
}
puts "  linked: $_nmacro SRAM macro instance(s)"
unset -nocomplain _nmacro

# =============================================================================
#  OPTIONAL RETARGET.
#
#  Set PR_PERIOD (ns) to re-report this fixed netlist against a different
#  clock.  Nothing is re-synthesised -- the gates do not move -- so this
#  answers exactly one question, which is the question you have right now:
#  "what period DOES this netlist meet?"  Leave it unset to report against
#  constraints.sdc as-is.
# =============================================================================
if {[info exists PR_PERIOD]} {
    puts ""
    puts "  RETARGET: re-reporting the SAME netlist at $PR_PERIOD ns"
    puts "            (was $CLK_PERIOD ns).  No gates change."
    #  Redefine, do not -add.  `-add` on a port that already carries a clock
    #  of the same name is a duplicate-definition error, and a second clock on
    #  the same port with a different name would give you two clock domains and
    #  a timing report that is nonsense rather than retargeted.
    if {[pr_try "retarget clock" \
            "create_clock -name $CLK_NAME -period $PR_PERIOD \[get_ports $CLK_PORT\]" \
            "update_clock -period $PR_PERIOD \[get_clocks $CLK_NAME\]" \
            "set_db \[get_clocks $CLK_NAME\] .period $PR_PERIOD"]} {
        set CLK_PERIOD $PR_PERIOD
    } else {
        puts "  *** retarget did not take -- reporting against constraints.sdc"
        puts "  *** at $CLK_PERIOD ns instead.  Do not read the summary as if"
        puts "  *** it were the retargeted number."
    }
    puts ""
}

# =============================================================================
#  THE SDC -- the other file that came out empty.
# =============================================================================
gx_write_sdc asic/syn/out/${DESIGN}_syn

# =============================================================================
#  THE REPORTS.
# =============================================================================
source asic/scripts/report_all.tcl
report_stage $PR_STAGE asic/syn/rpt

puts "\n================================================================"
puts " REPORTS REBUILT from $PR_NETLIST"
puts "   asic/syn/rpt/${PR_STAGE}_00_SUMMARY.txt    <- read this one first"
puts "   asic/syn/out/${DESIGN}_syn.sdc             <- setup-view constraints"
puts ""
puts " Nothing was re-synthesised.  The netlist is untouched."
puts "================================================================\n"
exit
