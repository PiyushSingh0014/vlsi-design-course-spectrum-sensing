#  --- added by asic/scripts/patch_isblock.py -------------------------------
#  'is_block' is not a base_cell attribute in Innovus 21.15 (IMPDBTCL-248).
#  fp_macro_insts tries base_class == block first, then three fallbacks.
#  Sourcing twice is harmless: redefining a Tcl proc is not an error.
source asic/pnr/fp_compat.tcl
#  --------------------------------------------------------------------------
# =============================================================================
#  report_all.tcl -- ONE report set, produced identically at every stage.
#
#      report_stage syn   asic/syn/rpt
#      report_stage place asic/pnr/rpt
#      report_stage cts   asic/pnr/rpt
#      report_stage route asic/pnr/rpt
#
#  WHY A SHARED SCRIPT.  A thesis chapter is only as good as its ability to
#  say "area went from X to Y and here is why".  That needs the SAME report,
#  with the SAME options, at every stage -- otherwise you are comparing a
#  Genus area estimate against an Innovus placed area and calling the
#  difference a result.  Every file below is numbered so the directory reads
#  in the order you should read it, and every stage writes the same numbers to
#  the same filenames with a stage prefix.
#
#  It works in both Genus and Innovus; the command sets differ and it detects
#  which tool it is running in.
#
# -----------------------------------------------------------------------------
#  WHAT WENT WRONG ON 12 SEP 2026, AND WHAT CHANGED HERE.
#
#  The 1 h 22 m synthesis run finished cleanly -- "Normal exit", a 56.8 MB
#  netlist, a 105.3 MB SDF, the whole Innovus handoff set -- and left a report
#  directory containing exactly one file, and that file was empty.
#
#  Cause, in full:  the Genus branch below opened with
#          report_timing ... -path_type full_clock_expanded
#  `full_clock_expanded` is an INNOVUS spelling.  Genus said so plainly:
#          The supported values for -path_type are 'full_clock', 'endpoint',
#          'full' and 'summary'
#  Genus had already opened syn_10_timing_setup.rpt for the redirect, so the
#  file existed and was empty.  The error then propagated out of report_stage,
#  the enclosing catch in run_genus.tcl caught it, and AREA, POWER, CLOCK
#  GATING, MEMORIES and the SUMMARY were never attempted at all.
#
#  Two rules now, and rpt_try below is the whole implementation of them:
#
#    1. EVERY REPORT IS INDEPENDENT.  One report this tool will not produce
#       must not cost you the other eleven.  There is no shared failure path.
#
#    2. A REPORT THAT DID NOT RUN SAYS SO IN ITS OWN FILE.  An empty .rpt in a
#       results directory is indistinguishable from a measurement of zero, and
#       that is exactly how a missing number becomes a wrong number in a
#       printed document.  Every file that is not a result is overwritten with
#       the reason it is not one, and the reasons are collected and printed
#       again at the end of the stage so they cannot scroll past unnoticed.
# =============================================================================

if {![info exists ::RPT_FAILED]} { set ::RPT_FAILED {} }

proc in_innovus {} { return [expr {[info commands report_timing] ne "" &&
                                   [info commands place_opt_design] ne ""}] }

# =============================================================================
#  rpt_try -- run the first spelling of a report that this tool accepts.
#
#      rpt_try <label> <outfile|""> <cmd> ?<fallback cmd> ...?
#
#  Each cmd is a COMPLETE command string; the redirect is appended here so the
#  caller never has to repeat it.  Preferred spelling first.  Fallbacks exist
#  because the same report is spelled differently in Genus and Innovus and
#  between Genus releases, and discovering that costs a run every time.
# =============================================================================
proc rpt_try {label out args} {
    set last "no command supplied"
    foreach c $args {
        set cmd $c
        if {$out ne ""} { append cmd " > $out" }
        if {![catch {uplevel #0 $cmd} m]} {
            #  Succeeded, but produced nothing.  Say which, rather than leaving
            #  a zero-byte file that reads like a measurement.
            if {$out ne "" && [file exists $out] && [file size $out] == 0} {
                set fh [open $out w]
                puts $fh "EMPTY -- $label"
                puts $fh ""
                puts $fh "The command below returned without error but wrote no"
                puts $fh "output.  That usually means there was nothing to"
                puts $fh "report, not that the number is zero."
                puts $fh "    $c"
                close $fh
            }
            return 1
        }
        set last $m
    }
    lappend ::RPT_FAILED [format "%-24s %s" $label [string map [list \n " "] $last]]
    puts "    (skipped) $label -- $last"
    if {$out ne ""} {
        set fh [open $out w]
        puts $fh "NOT PRODUCED -- $label"
        puts $fh ""
        puts $fh "reason:"
        puts $fh "    $last"
        puts $fh ""
        puts $fh "spellings tried, in order:"
        foreach c $args { puts $fh "    $c" }
        puts $fh ""
        puts $fh "This file is deliberately not empty.  An empty report is"
        puts $fh "indistinguishable from a measurement of zero."
        close $fh
    }
    return 0
}

proc report_stage {stage dir} {
    global DESIGN CLK_PERIOD
    file mkdir $dir
    set p "$dir/${stage}"
    set ::RPT_FAILED {}

    puts "\n  ---- reports: $stage -> $dir ----"

    # -- 1. timing ------------------------------------------------------------
    #  -max_paths 50 -nworst 5 : fifty paths, but no more than five ending at
    #  the same endpoint.  Without -nworst a single congested endpoint fills
    #  the whole report with the same path fifty times and you learn nothing.
    if {[in_innovus]} {
        rpt_try "timing setup" ${p}_10_timing_setup.rpt \
            {report_timing -late -max_paths 50 -nworst 5 -path_type full_clock_expanded} \
            {report_timing -late -max_paths 50 -nworst 5 -path_type full_clock} \
            {report_timing -late -max_paths 50 -nworst 5}
        rpt_try "timing hold" ${p}_11_timing_hold.rpt \
            {report_timing -early -max_paths 50 -nworst 5 -path_type full_clock_expanded} \
            {report_timing -early -max_paths 50 -nworst 5 -path_type full_clock} \
            {report_timing -early -max_paths 50 -nworst 5}
        #  THE SIGNOFF SWITCH MUST MATCH THE STAGE.  timeDesign -postRoute at
        #  the PLACE stage asks Innovus to sign off against parasitics that do
        #  not exist yet; it either errors or reports a number that means
        #  nothing.  Pick the flag from the stage name.
        set _td [dict get {place -preCTS  cts -postCTS  route -postRoute} \
                     [expr {[dict exists {place 1 cts 1 route 1} $stage] ? $stage : "route"}]]
        rpt_try "signoff timing ($_td)" "" \
            "timeDesign $_td -expandedViews -numPaths 50 -outDir $dir -prefix ${stage}_signoff" \
            "timeDesign $_td -numPaths 50 -outDir $dir -prefix ${stage}_signoff"
        rpt_try "violators" ${p}_12_violators.rpt {report_constraint -all_violators}
    } else {
        #  GENUS.  -path_type full_clock_expanded DOES NOT EXIST HERE.  Genus's
        #  own message lists the four values it takes:
        #      'full_clock', 'endpoint', 'full' and 'summary'
        #  full_clock is the closest equivalent: it expands the launch and
        #  capture clock paths, which is the reason you wanted "expanded".
        rpt_try "timing setup" ${p}_10_timing_setup.rpt \
            {report_timing -max_paths 50 -nworst 5 -path_type full_clock} \
            {report_timing -max_paths 50 -nworst 5 -path_type full} \
            {report_timing -max_paths 50 -nworst 5}

        #  THE DECISION REPORT.  -path_type full is the DATA path only (no
        #  expanded clock, so no second table to confuse a reader or a
        #  parser), and -split_delay shows DRIVER and LOAD delay as separate
        #  rows.  That is the cell-versus-wire split, straight from the tool,
        #  and it is the number that decides whether the fix is pipelining or
        #  a floorplan.  Five paths, one per endpoint -- this is for reading,
        #  not for grepping.
        rpt_try "timing data path" ${p}_13_timing_datapath.rpt \
            {report_timing -max_paths 5 -nworst 1 -path_type full -split_delay -nets} \
            {report_timing -max_paths 5 -nworst 1 -path_type full -split_delay} \
            {report_timing -max_paths 5 -nworst 1 -path_type full}

        #  NO HOLD REPORT FROM GENUS, AND THAT IS CORRECT.
        #
        #  Genus 21.14's report_timing has no -early, no -late and no
        #  -check_type; its own usage text lists every option it takes and
        #  none of them selects a minimum-delay check.  That is not an
        #  omission.  Before CTS there is no clock tree -- Genus is working
        #  with ideal clocks -- so a pre-CTS hold number would be measuring a
        #  clock network that does not exist yet.  Hold is closed in Innovus
        #  after CTS, where report_timing -early is real.
        set fh [open ${p}_11_timing_hold.rpt w]
        puts $fh "NOT APPLICABLE AT THIS STAGE -- hold, in Genus"
        puts $fh ""
        puts $fh "Genus 21.14 report_timing has no -early / -late / -check_type."
        puts $fh "It reports maximum-delay (setup) paths only."
        puts $fh ""
        puts $fh "This is the right behaviour, not a missing feature: before CTS"
        puts $fh "the clock is ideal, so any hold number here would describe a"
        puts $fh "clock tree that has not been built.  Hold is analysed and fixed"
        puts $fh "in Innovus AFTER CTS:"
        puts $fh "    report_timing -early -max_paths 50 -nworst 5"
        puts $fh "and that report lands in the pnr stage as <stage>_11_timing_hold.rpt."
        puts $fh ""
        puts $fh "The fast corner (AV_fast, 1.1 V / 0 C) IS built and loaded --"
        puts $fh "see mmmc_syn.tcl -- so nothing needs adding for it later."
        close $fh

        rpt_try "timing lint" ${p}_12_lint.rpt {report_timing -lint}
    }

    # -- 2. area --------------------------------------------------------------
    #  Hierarchical, so the chapter can attribute area to node_1 / node_2 /
    #  the FFT / the CORDICs rather than quoting one flat number.
    rpt_try "area (hierarchical)" ${p}_20_area_hier.rpt \
        {report_area -depth 4} \
        {report_area}
    if {[in_innovus]} {
        rpt_try "area (flat)" ${p}_21_area_flat.rpt {report_area}
        rpt_try "summary"     "" "summaryReport -noHtml -outfile ${p}_22_summary.rpt"
    } else {
        rpt_try "gates"          ${p}_21_gates.rpt          {report_gates}
        rpt_try "area (physical)" ${p}_22_area_physical.rpt {report_area -physical}
    }

    # -- 3. power -------------------------------------------------------------
    #  YOU HAVE NO TYPICAL LIBRARY, so there is no typical power number.
    #  Report both corners and label them.  0.9 V / 125 C maximises leakage and
    #  minimises dynamic (P ~ V^2, and 0.9^2/1.1^2 = 0.67); 1.1 V / 0 C does the
    #  reverse.  Quote the pair, or quote one and say which.  Averaging them to
    #  manufacture a "typical" is not a thing.
    if {[in_innovus]} {
        rpt_try "set view slow" "" {set_analysis_view -setup AV_slow -hold AV_slow}
        rpt_try "power (slow)"  "" "report_power -outfile ${p}_30_power_slow_0p9V_125C.rpt"
        rpt_try "set view fast" "" {set_analysis_view -setup AV_fast -hold AV_fast}
        rpt_try "power (fast)"  "" "report_power -outfile ${p}_31_power_fast_1p1V_0C.rpt"
        rpt_try "restore views" "" {set_analysis_view -setup AV_slow -hold AV_fast}
    } else {
        rpt_try "power (slow)" ${p}_30_power_slow_0p9V_125C.rpt {report_power}
    }

    # -- 4. clock gating : Novelty 2, in gates --------------------------------
    #  This is the report that turns "we clock-gate the unused cosets" into a
    #  number a reviewer can check.  The mapped netlist had 864 TLATNTSCAX2.
    rpt_try "clock gating" ${p}_40_clock_gating.rpt {report_clock_gating}
    if {![in_innovus]} {
        #  -clock_gating takes a VALUE in Genus 21.14 ("report_power is missing
        #  an argument for option -clock_gating"), and it does not raise a Tcl
        #  error when it is wrong -- it prints and carries on, leaving an empty
        #  file behind.  Try the spelling with a value; the empty-file guard in
        #  rpt_try catches it either way.  report_clock_gating above is the
        #  report that actually matters for Novelty 2.
        rpt_try "clock-gating power" ${p}_41_cg_power.rpt \
            {report_power -clock_gating true} \
            {report_power -clock_gating 1}
    }

    # -- 5. memories ----------------------------------------------------------
    #  In a catch of its own: this is hand-written Tcl walking the instance
    #  list, and an attribute that a release spells differently must not take
    #  the summary down with it.
    if {[catch {report_memories ${p}_50_memories.rpt} m]} {
        lappend ::RPT_FAILED [format "%-24s %s" "memories" $m]
        puts "    (skipped) memories -- $m"
    }

    # -- 6. the one-page summary ---------------------------------------------
    if {[catch {write_stage_summary $stage ${p}_00_SUMMARY.txt} m]} {
        lappend ::RPT_FAILED [format "%-24s %s" "SUMMARY" $m]
        puts "    *** SUMMARY not written -- $m"
    } else {
        puts "  wrote ${p}_00_SUMMARY.txt"
    }

    # -- 7. say, once, what did not get produced ------------------------------
    if {[llength $::RPT_FAILED]} {
        puts ""
        puts "  [llength $::RPT_FAILED] report(s) not produced at stage '$stage':"
        foreach l $::RPT_FAILED { puts "      $l" }
        puts "  Each one left a file saying so.  The rest of the set is real."
        puts ""
    } else {
        puts "  all reports produced"
    }
}

# =============================================================================
#  report_memories -- every compiled SRAM instance, by geometry.
# =============================================================================
proc report_memories {path} {
    set fh [open $path w]
    puts $fh "compiled SRAM instances"
    puts $fh "-----------------------"
    set nmem 0
    if {[in_innovus]} {
        foreach i [fp_macro_insts] {
            puts $fh [format "  %-52s %s" [get_db $i .name] [get_db $i .base_cell.name]]
            incr nmem
        }
    } else {
        #  TWO THINGS THAT WERE WRONG HERE, both already fixed once in
        #  report_mem_manifest.tcl and missed here:
        #
        #   1. `.module.name == sram_1r1w` never matches.  Genus mangles a
        #      parameterised module into e.g.
        #          sram_1r1w_WIDTH21_DEPTH4095_AW12_OUT_REG1_SELF_CLR1
        #      so the comparison has to be a pattern.
        #   2. `.params.DEPTH.value` is not an attribute of a module, and Tcl's
        #      catch does NOT suppress the Error line Genus prints -- that is
        #      where the 44 red TUI-183 messages came from.  The geometry is in
        #      the mangled name; read it from there.
        #
        #  In a SRAM_MACRO build the memories are library cells, not modules, so
        #  look for those first and fall back to the behavioural spelling.
        set _found 0
        if {![catch {set _blocks [get_db insts -if {.base_cell.name == SRAM2P_*}]}]} {
            foreach i $_blocks {
                puts $fh [format "  %-52s %s" [get_db $i .name] [get_db $i .base_cell.name]]
                incr nmem ; set _found 1
            }
        }
        if {!$_found} {
            catch {
                foreach i [get_db insts -if {.module.name == sram_1r1w*}] {
                    set _mn "" ; catch {set _mn [get_db $i .module.name]}
                    if {[regexp {WIDTH(\d+)_DEPTH(\d+)} $_mn -> _w _d]} {
                        puts $fh [format "  %-52s %sx%s" [get_db $i .name] $_d $_w]
                    } else {
                        puts $fh [format "  %-52s %s" [get_db $i .name] $_mn]
                    }
                    incr nmem
                }
            }
        }
        unset -nocomplain _blocks _found _mn _w _d
    }
    puts $fh "\ntotal: $nmem"
    close $fh
}

# =============================================================================
#  rpt_scrape_slack -- read the worst slack out of a timing report.
#
#  WHY NOT JUST ASK THE TOOL.  `get_property [get_timing_paths] slack` is the
#  legacy-RC spelling, `get_db [get_timing_paths] .slack` the Stylus one, and
#  each returns in a different unit depending on the library's time_unit.  The
#  REPORT is unambiguous -- it prints "Slack:=  -1262" and labels its own
#  columns "(ps)" -- and it is the same text in every release.  So try the
#  attributes first for speed, and fall back to reading the file we just wrote.
#
#  Returns slack in NANOSECONDS, or "" if it could not be determined.
# =============================================================================
proc rpt_scrape_slack {path} {
    if {![file exists $path]} { return "" }
    set fh [open $path r] ; set txt [read $fh] ; close $fh

    #  Unit detection, from the report's own column header.  Genus prints the
    #  path table with "Trans Delay Arrival" over a "(ps)" row.  If that is
    #  there the numbers are picoseconds; otherwise assume library units (ns).
    set scale 1.0
    if {[regexp {\(fF\)[^\n]*\(ps\)|\(ps\)} $txt]} { set scale 0.001 }
    #  Publish it.  Every other timing number the tool hands back -- .tns above
    #  all -- is in the SAME raw unit as this report, and converting one while
    #  leaving the other is how a summary ends up printing
    #      WNS  -1.262 ns      TNS  1092416.0 ns
    #  which is the same number expressed two ways and one of them is wrong by
    #  1000x.  It also looks plausible, which is worse.
    set ::RPT_TIME_SCALE $scale

    set worst ""
    foreach line [split $txt "\n"] {
        if {[regexp {Slack\s*:?=\s*(-?[0-9.]+)} $line -> v]} {
            if {$worst eq "" || $v < $worst} { set worst $v }
        }
    }
    if {$worst eq ""} { return "" }
    return [expr {$worst * $scale}]
}

# =============================================================================
#  write_stage_summary -- the page you actually put in the thesis.
#
#  Every line is a number plus the claim it supports.  If a number is missing
#  the line says so instead of printing a zero, because a zero that means
#  "not measured" is how a wrong figure ends up in a printed document.
# =============================================================================
proc write_stage_summary {stage path} {
    global DESIGN CLK_PERIOD

    # -- slack -----------------------------------------------------------------
    #  THE REPORT IS THE PRIMARY SOURCE, not the attribute, and the reason is
    #  units.  `get_property ... slack` returns the library time unit, which
    #  for gsclib045 is 1 ns; the REPORT prints picoseconds and labels its own
    #  columns "(ps)".  Two sources, two units, one of them silently wrong by
    #  1000x -- and the wrong one still formats as a plausible number.  The
    #  report says what unit it is in, so read that, and keep the attribute as
    #  a cross-check that is PRINTED rather than silently preferred.
    set dir_ [file dirname $path]
    set wns [rpt_scrape_slack [file join $dir_ "${stage}_10_timing_setup.rpt"]]
    set wns_src "from ${stage}_10_timing_setup.rpt"

    set wns_attr ""
    catch {
        if {[in_innovus]} {
            set s [get_db [get_db timing_paths -if {.view.is_setup}] .slack]
            set wns_attr [lindex [lsort -real $s] 0]
        } else {
            set wns_attr [get_property [get_timing_paths] slack]
        }
    }
    if {![string is double -strict $wns] && [string is double -strict $wns_attr]} {
        set wns $wns_attr
        set wns_src "from the timing-path attribute (report unreadable)"
    }
    if {![string is double -strict $wns]} { set wns "n/a" ; set wns_src "NOT MEASURED" }

    #  .tns exists on a Genus design; .whs and .core_density do NOT -- each
    #  one is a TUI-183 that Genus prints straight through the catch, so they
    #  are only asked for where they exist.  Hold has no pre-CTS meaning
    #  anyway; see the hold file this stage writes.
    set tns "n/a" ; set whs "n/a (pre-CTS -- see ${stage}_11_timing_hold.rpt)"
    set tns_raw ""
    catch { set tns_raw [get_db current_design .tns] }
    if {[string is double -strict $tns_raw]} {
        set sc 1.0
        if {[info exists ::RPT_TIME_SCALE]} { set sc $::RPT_TIME_SCALE }
        #  Genus hands back TNS as a MAGNITUDE.  Total negative slack is
        #  negative by definition; print it that way so it cannot be read as
        #  a positive margin.
        set tns [format "%.3f" [expr {-1.0 * abs($tns_raw) * $sc}]]
    }
    if {[in_innovus]} {
        catch { set whs [get_db current_design .whs] }
        if {![string is double -strict $whs]} {
            set h [rpt_scrape_slack [file join $dir_ "${stage}_11_timing_hold.rpt"]]
            if {[string is double -strict $h]} { set whs $h }
        }
    }

    set area "n/a" ; set cells "n/a" ; set util "n/a (Innovus only)"
    catch { set area  [get_db current_design .area] }
    catch { set cells [llength [get_db insts]] }
    if {[in_innovus]} { catch { set util [get_db current_design .core_density] } }

    set fmax "n/a" ; set sense "n/a" ; set arr "n/a"
    if {[string is double -strict $wns]} {
        set arr  [expr {$CLK_PERIOD - $wns}]
        set fmax [format "%.1f" [expr {1000.0 / $arr}]]
        set sense [format "%.1f" [expr {124100.0 * $arr / 1000.0}]]
        set arr  [format "%.3f" $arr]
    }

    set fh [open $path w]
    puts $fh "================================================================"
    puts $fh " HE-MCWSS  M = 2   --   $DESIGN   --   stage: $stage"
    puts $fh " gpdk045 / gsclib045      target period $CLK_PERIOD ns"
    puts $fh "================================================================"
    puts $fh ""
    puts $fh " TIMING"
    puts $fh [format "   WNS setup            %s ns   (%s)" $wns $wns_src]
    if {[string is double -strict $wns] && [string is double -strict $wns_attr]
        && abs($wns - $wns_attr) > 0.02} {
        puts $fh [format "   (cross-check: the timing-path attribute says %s --" $wns_attr]
        puts $fh "    if that is 1000x the line above it is a unit mismatch and"
        puts $fh "    the line above is the right one; if it is merely close,"
        puts $fh "    the report is showing a different view.  Either way, do"
        puts $fh "    not quote a number until you know which.)"
    }
    puts $fh [format "   TNS setup            %s ns" $tns]
    puts $fh [format "   WNS hold             %s ns" $whs]
    puts $fh [format "   achieved period      %s ns      <- T - WNS" $arr]
    puts $fh [format "   Fmax                 %s MHz      <- 1/(T - WNS)" $fmax]
    if {[string is double -strict $wns] && $wns < 0} {
        puts $fh ""
        puts $fh "   *** SETUP IS NOT MET AT $CLK_PERIOD ns. ***"
        puts $fh "   Fmax above is what this netlist actually runs at.  It is a"
        puts $fh "   real number and it is the one to quote -- but quote it as"
        puts $fh "   Fmax, never as 'we closed timing at $CLK_PERIOD ns'."
    }
    puts $fh ""
    puts $fh " THE HEADLINE CLAIM"
    puts $fh [format "   sensing period       %s us       <- 124,100 cycles" $sense]
    puts $fh "   baseline (Lopez-Parrado & Velasco-Medina 2016)   545.92 us"
    if {[string is double -strict $sense]} {
        puts $fh [format "   speed-up             %.2fx" [expr {545.92 / $sense}]]
        puts $fh ""
        puts $fh "   CAVEAT, and state it in the chapter: the 2016 baseline is a"
        puts $fh "   different technology and a different N0.  This number is a"
        puts $fh "   sensing-time comparison at equal N0 = 8192, not a like-for-"
        puts $fh "   like silicon comparison.  Quote it with that sentence"
        puts $fh "   attached or a reviewer will attach it for you."
    }
    puts $fh ""
    #  current_design .area is CELL AREA PLUS the net-area estimate, not cell
    #  area alone -- it matches the "Total Area" column of report_area, not the
    #  "Cell Area" one.  Label it for what it is; 4.28 mm2 and 3.98 mm2 are
    #  different claims and a chapter should not mix them.
    if {[string is double -strict $area]} {
        set area [format "%.0f" $area]
    }
    puts $fh " AREA"
    puts $fh [format "   total area           %s um^2   (cells + net estimate)" $area]
    if {[string is double -strict $area]} {
        puts $fh [format "                        %.3f mm^2" [expr {$area / 1.0e6}]]
    }
    puts $fh [format "   instances            %s" $cells]
    puts $fh [format "   core utilisation     %s" $util]
    puts $fh "   (the cell-only figure and the macro share are in"
    puts $fh "    ${stage}_21_gates.rpt, bottom table)"
    puts $fh ""
    puts $fh " CORNERS"
    puts $fh "   setup   slow_vdd1v0   0.9 V  125 C"
    puts $fh "   hold    fast_vdd1v0   1.1 V    0 C"
    puts $fh "   power   reported at BOTH -- there is no typical library"
    if {![info exists ::RC_QUALIFIED] || !$::RC_QUALIFIED} {
        puts $fh ""
        puts $fh " *** RC EXTRACTION UNQUALIFIED ***"
        puts $fh "   No valid 45 nm cap table / QRC file.  The supplied"
        puts $fh "   cln28hpl capTbl is TSMC 28 nm and was NOT used."
        puts $fh "   Area and the layout are real; post-route TIMING is an"
        puts $fh "   estimate.  Do not present it as signoff."
    }
    if {[info exists ::RPT_FAILED] && [llength $::RPT_FAILED]} {
        puts $fh ""
        puts $fh " *** [llength $::RPT_FAILED] REPORT(S) IN THIS SET WERE NOT PRODUCED ***"
        foreach l $::RPT_FAILED { puts $fh "   $l" }
        puts $fh "   Their files say so rather than being empty.  Do not read a"
        puts $fh "   missing report as a zero."
    }
    puts $fh ""
    puts $fh " WHERE THE REST IS"
    puts $fh "   ${stage}_10_timing_setup.rpt   50 worst setup paths, 5 per endpoint"
    puts $fh "   ${stage}_11_timing_hold.rpt    hold, at the FAST corner"
    puts $fh "   ${stage}_20_area_hier.rpt      area by module -- node_1 / node_2 / FFT"
    puts $fh "   ${stage}_30_power_slow*.rpt    power, 0.9 V 125 C"
    puts $fh "   ${stage}_31_power_fast*.rpt    power, 1.1 V 0 C"
    puts $fh "   ${stage}_40_clock_gating.rpt   Novelty 2, as inserted ICG cells"
    puts $fh "   ${stage}_50_memories.rpt       every compiled SRAM instance"
    puts $fh "================================================================"
    close $fh
}
