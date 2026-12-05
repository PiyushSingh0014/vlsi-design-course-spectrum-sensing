# =============================================================================
#  run_genus.tcl -- HE-MCWSS M = 2, RTL -> gates.
#
#      cd <repo root>
#      genus -f asic/syn/run_genus.tcl -log asic/syn/log/genus
#
#  RUN IT FROM THE REPO ROOT.  Nothing here reads a .hex any more -- that was
#  the FPGA trap -- but the HDL search path is relative and the reports land
#  under asic/syn/, so the working directory still matters.
#
#  OUTPUT
#      asic/syn/out/cwss_m2_asic_top_syn.v    the netlist
#      asic/syn/out/cwss_m2_asic_top_syn.sdc  constraints, forward-annotated
#      asic/syn/out/cwss_m2_asic_top_syn.sdf  delays, for the post-syn GLS
#      asic/syn/rpt/*.rpt                     everything you will quote
# =============================================================================

source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

# =============================================================================
#  DO NOT OVERWRITE A COMPLETED RUN.
#
#  asic/syn/out/ holds a 56.8 MB netlist, a 105.3 MB SDF and the whole Innovus
#  handoff set that cost 1 h 22 m to produce.  Starting this script again used
#  to write straight over them, so a synthesis experiment that turned out worse
#  than the baseline also destroyed the baseline.  Archive first; it costs a
#  rename.  Delete the old directories yourself when you are sure.
# =============================================================================
if {[file exists asic/syn/out/${DESIGN}_syn.v]} {
    set _stamp [clock format [clock seconds] -format %Y%m%d_%H%M%S]
    foreach _d {out rpt} {
        if {[file isdirectory asic/syn/$_d]} {
            file rename asic/syn/$_d asic/syn/${_d}_$_stamp
        }
    }
    puts ""
    puts "  previous run archived -> asic/syn/out_$_stamp , asic/syn/rpt_$_stamp"
    puts "  (if you still needed its reports, run post_reports.tcl against it"
    puts "   with  set PR_NETLIST asic/syn/out_$_stamp/${DESIGN}_syn.v )"
    puts ""
    unset -nocomplain _stamp _d
}

file mkdir asic/syn/out
file mkdir asic/syn/rpt
file mkdir asic/syn/log

set_db information_level 7

# =============================================================================
#  RUN OPTIONS FROM THE ENVIRONMENT.
#
#  So the three switches below can be chosen without editing this file:
#
#      setenv RETIME 0                    # csh:  no retiming at all
#      setenv RETIME_SCOPE design         #       retime the whole design
#      setenv SUPER_THREAD 1              #       fork 4 servers again
#      genus -f asic/syn/run_genus.tcl -log asic/syn/log/genus_<name>
#
#      RETIME=0 genus -f ...              # bash equivalent
#
#  An explicit `set RETIME ...` before sourcing this script still wins.
# =============================================================================
foreach _opt {RETIME RETIME_SCOPE SUPER_THREAD} {
    if {![info exists $_opt] && [info exists ::env($_opt)]} {
        set $_opt $::env($_opt)
        puts "  option from environment: $_opt = [set $_opt]"
    }
}
unset -nocomplain _opt

#  4, not 8.  This machine has 6 cores / 12 threads and 15.2 GB, and 15.2 GB is
#  the binding constraint on this design, not the cores -- the behavioural build
#  was killed by the OOM killer at 21.1 GB.  4 gives most of the speed-up with
#  room to spare.  Raise it if you have watched a full run's peak RSS and it is
#  comfortable.
#
# =============================================================================
#  SUPER_THREAD -- default 0, and here is why.
#
#  With super-threading on, Genus enables Partition Based Synthesis, and on
#  THIS design PBS produces exactly ONE partition:
#
#      The inst 'pbs_genopt_0' is selected as pbs candidate.
#      The instance cnt is: '617169'.
#      Sending 'pbs_genopt_0 ...' to server 'localhost_1_3'...
#
#  One partition sent to one forked child.  The other three servers sit idle.
#  So super-threading buys NO parallelism here -- the generic optimisation is
#  serial either way -- while adding the one failure mode that can cost a whole
#  night: if that child is killed (15.2 GB, and the parent is already holding
#  2.7 GB when it forks), the parent blocks on a dead socket with no timeout
#  and never returns.  asic/syn/log/genus_retime.log is that run.  Its last
#  line is the "Sent ..." line above, and it sat there for 8.5 hours.
#
#  Nothing gained, a night at risk.  Off by default.
#
#  Set SUPER_THREAD 1 before sourcing this script to restore the old behaviour;
#  it is worth trying only if PBS ever partitions this design into more than
#  one candidate, which is the condition under which it would actually help.
# =============================================================================
if {![info exists SUPER_THREAD]} { set SUPER_THREAD 0 }

if {$SUPER_THREAD} {
    set_db max_cpus_per_server 4
    set_db super_thread_servers "localhost"
    puts "  super-threading: ON (4 servers) -- see the note above about PBS"
} else {
    set_db max_cpus_per_server 1
    catch { set_db super_thread_servers "" }
    catch { set_db auto_super_thread false }
    #  VERIFY, DO NOT ASSUME -- auto_super_thread can turn it back on by itself,
    #  and the whole point of this block is that a forked child cannot hang us.
    set _st "?"
    catch { set _st [get_db super_thread_servers] }
    if {$_st ne "" && $_st ne "{}" && $_st ne "?"} {
        puts ""
        puts "  !! super_thread_servers still reads '$_st'.  Genus may still fork."
        puts "  !! If the log stops after a \"Sent 'pbs_genopt_0 ...'\" line, that"
        puts "  !! is the hang described above -- kill it, do not wait."
        puts ""
    } else {
        puts "  super-threading: OFF (no forked servers, so no socket to hang on)"
    }
    unset -nocomplain _st
}

# =============================================================================
# 1. LIBRARIES
# =============================================================================
# =============================================================================
#  CLOCK GATING -- SET BEFORE read_mmmc, NOT JUST BEFORE elaborate.
#
#  This is Novelty 2.  `if (sys_en)` / `if (front_en)` all over the RTL become
#  real TLATNTSCAX* integrated clock-gating cells, and the logic-only run put
#  319 of them in, gating 99.99% of the flops at 76% average toggle saving.
#  Lose them and the power number in the report is measuring a different chip.
#
#  IT MUST COME BEFORE read_mmmc.  read_mmmc itself creates a design object
#  ('design:__default_mmmc_spec'), and from that moment Genus refuses:
#      Warning : The 'lp_insert_clock_gating' attribute should be set before
#                elaboration. [POPT-104]
#              : The design 'design:__default_mmmc_spec' is already read.
#                The attribute will not be set.
#  -- a WARNING, so the run carries on and hands you a netlist with no clock
#  gating in it at all.  "Before elaborate" was not early enough; the
#  logic-only script got away with it only because it never called read_mmmc.
#
#  lp_clock_gating_cell, lp_clock_gating_style and lp_clock_gating_min_flops are
#  NOT attributes in Genus 21.14 -- each one is a TUI-182 that kills the run.
#  Genus picks TLATNTSCAX2 on its own, which is what we wanted anyway, so they
#  go through gx_set and a release that does have them will still use them.
gx_set lp_insert_clock_gating true
gx_set lp_clock_gating_prefix CG_
if {[llength $CLKGATE_CELLS]} {
    gx_set lp_clock_gating_cell $CLKGATE_CELLS
}

#  Verify, do not assume.  POPT-104 is a warning; this turns it into a stop.
set _cg ""
catch {set _cg [get_db lp_insert_clock_gating]}
if {$_cg ne "true" && $_cg ne "1"} {
    puts ""
    puts "  *** lp_insert_clock_gating reads back '$_cg', not true."
    puts "  *** No integrated clock-gating cells would be inserted, Dynamic"
    puts "  *** Coset Scaling would not exist in the netlist, and the power"
    puts "  *** figure would describe a different design.  Stopping."
    puts ""
    error "clock gating attribute did not take"
}
puts "  lp_insert_clock_gating: true (set before read_mmmc)"
unset -nocomplain _cg

# =============================================================================
read_mmmc asic/syn/mmmc_syn.tcl
read_physical -lef [concat [list $TECH_LEF $STD_LEF] $SRAM_LEF]

#  Physical LEF during SYNTHESIS is not optional for a design with 3.9 Mbit of
#  macros.  Without it Genus uses wire-load models, which for a 2 mm^2 die with
#  a dozen SRAMs in the middle are not wrong by a few percent -- they are
#  wrong by a factor.  With LEF, `interconnect_mode ple` gives Genus a real
#  placement-based estimate and the synthesis WNS starts meaning something.
#  Set it, then CHECK it took.  A raw set_db that the release spells
#  differently would kill the run at minute three; a silent gx_set fallback
#  would be worse -- the run would finish in wireload mode and every timing
#  number in the report would rest on a different, much weaker basis without
#  saying so anywhere.  So: try, verify, and stop loudly if it did not stick.
gx_set interconnect_mode ple
set _im ""
catch {set _im [get_db interconnect_mode]}
if {$_im ne "ple"} {
    puts ""
    puts "  *** interconnect_mode is '$_im', not 'ple'."
    puts "  *** Genus would estimate wire delay from a wireload model instead of"
    puts "  *** from the LEF.  For a ~4 mm2 die with 40 SRAM macros in it that is"
    puts "  *** not a small error, and the WNS this run reports would not mean"
    puts "  *** what the report says it means.  Stopping."
    puts ""
    error "interconnect_mode did not take"
}
puts "  interconnect_mode: ple (LEF-based estimation)"
unset -nocomplain _im

# =============================================================================
# 2. READ AND ELABORATE
#
#  ORDER IS LOAD-BEARING.  asic/rtl and asic/patches are read FIRST, and the
#  four files they replace are never read from rtl/ at all:
#      xilinx_simple_dual_port_2_clock_ram.v  von_mises_rom.v
#      vector_accumulator.v                   phase_diff_engine.v
#  adc_replay.v is not read either -- 4.46 Mbit of stimulus ROM has no place
#  in silicon.
# =============================================================================
#  `set_db hdl_search_path` is the LEGACY attribute name.  Stylus Genus -- which
#  is what this install runs, see "genus_compat: Stylus (set_db)" in the log --
#  spells it init_hdl_search_path.  gx_search_paths picks the right one, and it
#  is the spelling the logic-only run proved.  The library path is already set
#  by read_mmmc, so only the HDL path matters here; pass the PDK dir anyway so
#  the two scripts stay identical.
gx_search_paths [list $GSCLIB] {./rtl ./asic/rtl ./asic/patches}
gx_set hdl_error_on_blackbox      true
gx_set hdl_track_filename_row_col true

set ASIC_FILES {
    asic/rtl/sram_1r1w.v
    asic/rtl/xilinx_simple_dual_port_2_clock_ram.v
    asic/rtl/von_mises_rom.v
    asic/rtl/reset_sync.v
    asic/patches/vector_accumulator.v
    asic/patches/phase_diff_engine.v
    asic/patches/psd_accumulator.v
    asic/patches/cordic.v
    asic/patches/cordic_vectoring.v
    asic/patches/cordic_rotation.v
    asic/patches/cordic_vectoring_two.v
    asic/patches/twiddle_rom.v
    asic/rtl/cwss_m2_asic_top.v
}
#  The last three shadow constant tables that were filled by `initial` blocks.
#  Vivado turns those into LUT/FF/BRAM INIT strings; Genus ignores them and the
#  table ends up undriven (ELABUTL-125), i.e. constant zero.  Read the headers
#  of the patch files -- this is the single most dangerous FPGA habit in the
#  port, because the RTL simulation still passes.
set SHADOWED {xilinx_simple_dual_port_2_clock_ram.v von_mises_rom.v
              vector_accumulator.v phase_diff_engine.v psd_accumulator.v
              cordic.v cordic_vectoring.v twiddle_rom.v
              cordic_rotation.v cordic_vectoring_two.v
              adc_replay.v}

set CORE_FILES {}
foreach f [lsort [glob rtl/*.v]] {
    if {[lsearch -exact $SHADOWED [file tail $f]] < 0} { lappend CORE_FILES $f }
}

puts "\n  reading [llength $ASIC_FILES] ASIC files + [llength $CORE_FILES] core files"
#  -sv, not -v2001: rtl/noise_floor_tracker.v and rtl/phase_zone_ladder.v
#  declare `localparam` inside a generate scope, which -v2001 rejects outright
#  (VLOGPT-9).  asic/patches/twiddle_rom.v now does the same thing deliberately.
#  gx_read_hdl is the single place that decision lives.
# =============================================================================
#  THE MACRO GATE.
#
#  This script builds the REAL design: sram_1r1w wired to compiled macros.  If
#  the macro collateral is not there, IMPL falls back to "BEHAV" and 3.49 Mbit
#  becomes 3.5 million flip-flops.  That is not a slow run, it is a run that
#  reached 4,756,184 generic instances and 21.1 GB on a 15.2 GB machine and was
#  killed by the OOM killer after an hour.  So check first and say so.
# =============================================================================
set SRAM_OK 1
foreach {_what _list} [list "slow .lib" $SRAM_LIB_SLOW \
                            "fast .lib" $SRAM_LIB_FAST \
                            "LEF"       $SRAM_LEF] {
    if {![llength $_list]} {
        puts "  *** missing SRAM $_what under $SRAM_HOME"
        set SRAM_OK 0
    }
}
if {!$SRAM_OK} {
    puts ""
    puts "  ============================================================"
    puts "   NO SRAM MACROS.  Stopping before synthesis, not after it."
    puts ""
    puts "   Generate them:"
    puts "     python3 asic/scripts/gen_sram_macros.py \\"
    puts "             --out sram_macros --min-bits 4096 --period $CLK_PERIOD"
    puts ""
    puts "   Or, to measure the LOGIC only with the memories black-boxed:"
    puts "     genus -f asic/syn/run_genus_logic.tcl"
    puts "  ============================================================"
    puts ""
    exit 1
}

#  SRAM_MACRO switches sram_1r1w's IMPL from "BEHAV" to "MACRO".  It is a
#  define because IMPL sits four levels down, out of reach of -parameters.
gx_read_hdl [concat $ASIC_FILES $CORE_FILES] SRAM_MACRO

elaborate $DESIGN

#  The reset synchroniser is protected AFTER syn_map (search for gx_preserve
#  below).  Doing it here is what threw
#      Error : Cannot preserve unmapped leaf instance. [TUI-210]
#  -- nothing is a mapped leaf cell until syn_map has run.
puts "\n  elaborated $DESIGN"

#  A black box here is almost always a file that did not get read, and Genus
#  will happily synthesise around it and give you a netlist with a hole in it.
#  Read the REPORT, do not query instance attributes.  `get_db insts -if
#  {.is_unresolved}` is a spelling that varies between Genus releases, and a
#  gate that throws on its own query is worse than no gate.  check_design's
#  wording is stable and is what the logic-only run already produced.
set _chk asic/syn/rpt/00_check_design.rpt
#  -multiple_driver, NOT -multiply_driven.  Genus 21.14's own usage text:
#      [-undriven] [-unloaded] [-unloaded_comb] [-multiple_driver]
#      [-unresolved] [-constant] ...
check_design -unresolved -multiple_driver -unloaded > $_chk
set _fh [open $_chk r] ; set _ct [read $_fh] ; close $_fh

if {![regexp {No unresolved references} $_ct]} {
    puts "\n  *** UNRESOLVED REFERENCES -- see $_chk"
    foreach _l [split $_ct "\n"] {
        if {[string trim $_l] ne "" && ![regexp {^\s*(-|=|$)} $_l]} { puts "      $_l" }
    }
    error "unresolved references; stopping before wasting six hours"
}

#  In THIS build there must also be no empty modules at all.  The logic-only
#  run legitimately had eight (the sram_1r1w black boxes); here every memory
#  resolves to a macro from the .lib, so an empty module means either a macro
#  is missing from the library set or sram_1r1w's M_NONE fallback has fired and
#  quietly tied that memory's output to zero.
if {![regexp {No empty modules} $_ct]} {
    puts "\n  *** EMPTY MODULES in the macro build -- see $_chk"
    puts "      Every sram_1r1w should have resolved to an SRAM2P_* library"
    puts "      cell.  Check that sram_macros/lib/*.lib is in the library set"
    puts "      and that G_MACRO has a branch for every geometry."
    error "empty modules in the macro build"
}
puts "  check_design: no unresolved references, no empty modules"
unset -nocomplain _chk _fh _ct _l

# =============================================================================
# 3. THE MEMORY MANIFEST
#
#  With SRAM_MACRO defined the arrays are library cells, so this now reports
#  how many of each MACRO got instantiated.  Check it against the manifest the
#  behavioural run produced (asic/syn/rpt/mem_manifest.rpt from
#  run_manifest.tcl): the two counts must match instance for instance.  If a
#  geometry is missing here, G_MACRO has no branch for it and sram_1r1w's
#  M_NONE fallback has quietly zeroed that memory.
# =============================================================================
source asic/scripts/report_mem_manifest.tcl

# =============================================================================
# 4. CONSTRAIN AND SYNTHESISE
# =============================================================================
init_design

#  Clock gating.  This is where Novelty 2 stops being an FPGA BUFGCE and
#  becomes real integrated clock-gating cells.  The RTL is already written for
#  it -- `if (sys_en)` and `if (front_en)` are everywhere -- so this costs one
#  attribute and buys most of the dynamic power in the design.
#  (clock gating was configured before elaborate -- see the macro gate above)

#  gx_set, not raw set_db.  An attribute that a given Genus release does not
#  recognise then prints a note and the run continues; raw set_db takes the
#  whole run down over a spelling.  That is how `lp_clock_gating_style` (TUI-182)
#  and `-T` on create_rc_corner (TUI-64) both cost a run.
gx_set syn_generic_effort   high
gx_set syn_map_effort       high
gx_set syn_opt_effort       high
gx_set leakage_power_effort high
gx_set dp_area_mode         true      ;# datapath: prefer area at equal timing

# =============================================================================
#  RETIMING -- the one lever that attacks THIS design's critical path without
#  touching a line of RTL.
#
#  THE PATH.  Every violating path in the 12 Sep run ran
#      G_CMULT3.IN_REG.{a,b,c,d}_r  ->  pre-adders  ->  21x18 multiply
#                                   ->  G_CMULT3.PROD_REG.k{1,2,3}_r
#  That stage carries a complete signed multiplier: 24 levels of logic, about
#  2.6 ns of pure cell delay at 0.9 V / 125 C even with NO wire delay at all
#  (measured -- that is what the logic-only run reported).  The very next stage
#      PROD_REG  ->  k1-k3 , k1+k2  ->  OUT_REG
#  is two adders, roughly half a nanosecond.  So the multiplier's two pipeline
#  stages are split about 2.6 ns / 0.5 ns.  Perfectly balanced they would be
#  about 1.55 ns each.
#
#  Retiming is exactly the transform that rebalances that: it moves PROD_REG
#  BACKWARDS into the carry-save tree, so part of the multiply lands in the
#  second stage where there is a nanosecond of slack going spare.  Latency does
#  not change, the interface does not change, and the function does not change
#  -- so, unlike adding a pipeline stage in the RTL, it needs no re-verification
#  of ALIGN_SKIP_C and no new simulation of the FFT alignment.  It costs area:
#  a cut through a CSA tree is wider than the 3 x KW bits it replaces, so
#  expect the flop count to rise.  Flops are ~7 um2 here and the die is
#  3.9 mm2, so a few thousand of them is a fraction of a percent.
#
#  IN_REG's own flops share glb_rst and sys_en with PROD_REG's, which is what
#  makes the cone retimable at all; the reset synchroniser is separately marked
#  .dont_retime by gx_preserve after syn_map.
#
#  SET RETIME 0 TO TURN IT OFF.  It is the ONE thing changed this round --
#  dp_area_mode stays true so the comparison against the 12 Sep run is clean.
#  If retiming alone does not close it, round 3 is dp_area_mode false, and only
#  then the RTL pipeline stage.
# =============================================================================
if {![info exists RETIME]}       { set RETIME 1 }
if {![info exists RETIME_SCOPE]} { set RETIME_SCOPE modules }   ;# modules | design

# -----------------------------------------------------------------------------
#  RETIME_SCOPE -- and why the default is "modules", not "design".
#
#  Setting .retime on the DESIGN asks Genus to retime all 617,169 instances as
#  one sequential graph.  Two things follow, and the second one is the killer:
#
#   1. It is expensive.  Retiming is superlinear in the size of the sequential
#      graph it is given, and this one has ~52k flops.
#
#   2. It DEFEATS PBS.  Retiming needs the whole sequential graph, so it cannot
#      be cut up.  Compare the two logs:
#         genus.log6 (no retiming) : 12 partitions over 4 servers, 245-520 s
#                                    each, generic opt done in ~25 minutes
#         13 Sep / today (design)  : ONE partition, 617,169 instances, one
#                                    server, the other three idle
#      So whole-design retiming turns a 25-minute parallel stage into a single
#      serial one of no known duration.  Today's run passed four hours in it.
#
#  Neither is necessary.  The violating path is entirely inside mult_r22sdf:
#      IN_REG.{a,b,c,d}_r -> pre-adders -> 21x18 multiply -> PROD_REG.k{1,2,3}_r
#  Retiming those modules is the whole benefit.  Scoping it there keeps the
#  sequential graph small AND lets PBS partition normally again.
#
#  RETIME_SCOPE design restores the old whole-design behaviour.  Budget a night
#  for it and read the note above first.
# -----------------------------------------------------------------------------

if {$RETIME} {
    #  Enable it BEFORE syn_generic: retiming influences which datapath
    #  architecture Genus picks, not just where the flops end up.
    set _rt_ok    0
    set _rt_used  ""

    if {$RETIME_SCOPE eq "modules"} {
        #  Find the multiplier modules.  Query spelling varies by release, so
        #  try each and keep the one that returns the most objects.
        set _rt_objs {}
        foreach _q {modules subdesigns hinsts} {
            if {[catch {set _r [get_db $_q -if {.name == *mult_r22sdf*}]}]} { continue }
            if {[llength $_r] > [llength $_rt_objs]} { set _rt_objs $_r }
        }
        foreach _m $_rt_objs {
            if {![catch {set_db $_m .retime true}]} { incr _rt_ok }
        }
        if {$_rt_ok} {
            set _rt_used "scoped: .retime true on $_rt_ok mult_r22sdf module(s)"
        } else {
            #  DO NOT silently fall back to the whole design.  That is the
            #  configuration that costs a night, and a fallback would hide it.
            puts ""
            puts "  *** RETIME_SCOPE is 'modules' but no mult_r22sdf module"
            puts "  *** accepted .retime, so nothing would be retimed."
            puts "  *** Objects the query returned: [llength $_rt_objs]"
            puts "  ***"
            puts "  *** Re-run with  set RETIME 0          (no retiming), or"
            puts "  ***              set RETIME_SCOPE design"
            puts "  *** -- but read the note above before choosing 'design'."
            puts ""
            error "scoped retiming matched no modules"
        }
    } else {
        foreach _cmd [list \
                "set_db [list design:$DESIGN] .retime true" \
                "set_db \[current_design\] .retime true" \
                "set_db retime true" \
                "set_attribute retime true /designs/$DESIGN"] {
            if {![catch {uplevel #0 $_cmd}]} { set _rt_ok 1 ; set _rt_used $_cmd ; break }
        }
        if {!$_rt_ok} {
            puts ""
            puts "  *** RETIMING DID NOT TAKE.  Every spelling was rejected."
            puts "  *** Run 'genus' interactively, then:  help retime"
            puts "  *** and set RETIME 0 to proceed without it in the meantime."
            puts ""
            error "retime attribute did not take"
        }
        puts ""
        puts "  !! RETIME_SCOPE = design: all 617,169 instances go to ONE PBS"
        puts "  !! partition on ONE server.  This stage prints nothing while it"
        puts "  !! runs and has taken over four hours here.  Ctrl-C now and use"
        puts "  !! RETIME_SCOPE modules unless you meant this."
        puts ""
    }

    gx_set retime_effort_level high
    gx_set retime_optimize_reset true

    #  VERIFY, DO NOT ASSUME.  The flop count printed after syn_opt is the only
    #  real evidence retiming ran: it must go UP.  If it does not, the WNS in
    #  this run's report is not a retimed number.
    puts "  retiming: ENABLED -- $_rt_used"
    set RETIME_USED $_rt_used
    unset -nocomplain _rt_ok _rt_used _rt_objs _rt_mods _cmd _q _r _m
} else {
    puts "  retiming: off (RETIME 0)"
}

foreach c $DONT_USE_CELLS { set_db [get_db base_cells $c] .avoid true }

puts "\n  ---- syn_generic ----"; syn_generic
puts "\n  ---- syn_map ----";     syn_map

#  Only now do the three synchroniser flops exist as library cells, which is
#  the only thing `preserve` accepts.  Merging or retiming them is the one
#  optimisation that turns a reset synchroniser back into the metastability
#  hazard it was built to remove.
gx_preserve *u_rst_sync* "reset synchroniser"


#  CHECKPOINT.  syn_opt is the long pole; if it dies you still want the mapped
#  netlist and its area, because that alone answers most of the questions.
write_hdl > asic/syn/out/${DESIGN}_premap.v
catch {report_area  > asic/syn/rpt/05_area_after_map.rpt}
catch {report_gates > asic/syn/rpt/06_gates_after_map.rpt}
puts "  checkpoint written: ${DESIGN}_premap.v"

#  SECOND NET ON NOVELTY 2.  The attribute check before read_mmmc says the
#  tool accepted the request; this says it actually happened.  The logic-only
#  run produced 319 TLATNTSCAX2 cells gating 39,907 of 39,912 flops.
#
#  Counted from the GATES REPORT, not from get_db.  Attribute names move
#  between releases and Genus prints its TUI-183 Error straight through a Tcl
#  catch, so an attribute query here would either be noisy or -- worse -- fail
#  and make this check report zero when the gating is fine.  report_gates has
#  a stable "clock_gating_integrated_cell" row; that is what we read.
set _gr asic/syn/rpt/06_gates_after_map.rpt
set _icg -1
if {[file exists $_gr]} {
    set _fh [open $_gr r] ; set _gt [read $_fh] ; close $_fh
    if {[regexp {clock_gating_integrated_cell\s+(\d+)} $_gt -> _n]} { set _icg $_n }
}
if {$_icg == 0} {
    puts ""
    puts "  *** NO integrated clock-gating cells in the mapped netlist."
    puts "  *** Novelty 2 (Dynamic Coset Scaling) is not in this design."
    puts "  *** Do not quote the power number from this run.  Stopping so you"
    puts "  *** find out now rather than from the report."
    puts ""
    error "clock gating produced zero ICG cells"
} elseif {$_icg < 0} {
    puts "  (clock gating: could not read $_gr -- check 40_clock_gating.rpt by hand)"
} else {
    puts "  clock gating: $_icg ICG cell(s) in the mapped netlist"
}
unset -nocomplain _gr _fh _gt _n _icg

#  Sequential-cell count BEFORE syn_opt, so the retiming check after it has
#  something to compare against.  Read from the report rather than queried,
#  for the same reason the ICG count is: attribute names move between releases
#  and Genus prints TUI-183 straight through a Tcl catch.
set _seq_pre -1
if {[file exists asic/syn/rpt/06_gates_after_map.rpt]} {
    set _fh [open asic/syn/rpt/06_gates_after_map.rpt r]
    set _gt [read $_fh] ; close $_fh
    if {[regexp {(?:^|\n)\s*sequential\s+(\d+)} $_gt -> _n]} { set _seq_pre $_n }
}
unset -nocomplain _fh _gt _n

puts "\n  ---- syn_opt ----";     syn_opt

# =============================================================================
#  DID RETIMING ACTUALLY RUN?
#
#  Retiming cuts a carry-save tree, and a cut through a CSA tree is wider than
#  the 3 x KW bits of PROD_REG it replaces.  So the sequential-cell count MUST
#  go up.  If it did not move, retiming was a no-op and the WNS below is the
#  un-retimed number wearing a retimed run's filename -- which is exactly the
#  failure mode that made POPT-104 expensive.
# =============================================================================
if {$RETIME} {
    catch {report_gates > asic/syn/rpt/07_gates_after_opt.rpt}
    set _seq_post -1
    if {[file exists asic/syn/rpt/07_gates_after_opt.rpt]} {
        set _fh [open asic/syn/rpt/07_gates_after_opt.rpt r]
        set _gt [read $_fh] ; close $_fh
        if {[regexp {(?:^|\n)\s*sequential\s+(\d+)} $_gt -> _n]} { set _seq_post $_n }
    }
    if {$_seq_pre > 0 && $_seq_post > 0} {
        puts ""
        puts [format "  sequential cells: %d after map -> %d after opt  (%+d)" \
                  $_seq_pre $_seq_post [expr {$_seq_post - $_seq_pre}]]
        if {$_seq_post <= $_seq_pre} {
            puts "  !! Retiming did NOT add registers.  Either the tool declined"
            puts "  !! to retime this cone, or the attribute never took.  Treat"
            puts "  !! the WNS in this run's report as the UN-retimed number and"
            puts "  !! do not record it as a retiming result."
        } else {
            puts "  Retiming moved registers into the multiplier cone, as intended."
        }
        puts ""
    } else {
        puts "  (could not read sequential-cell counts -- compare"
        puts "   06_gates_after_map.rpt and 07_gates_after_opt.rpt by hand)"
    }
    unset -nocomplain _fh _gt _n _seq_post
}
unset -nocomplain _seq_pre

# =============================================================================
# 5. OUTPUT
#
#  THE NETLIST GOES OUT FIRST AND UNCONDITIONALLY.  Everything after it is in a
#  catch, because losing six hours of synthesis to a write_sdf flag that this
#  Genus release spells differently would be an absurd way to lose six hours.
#  Each failure is reported by name so you know what to regenerate by hand.
# =============================================================================
write_hdl > asic/syn/out/${DESIGN}_syn.v
puts "  netlist  : asic/syn/out/${DESIGN}_syn.v"

# -----------------------------------------------------------------------------
#  PROVENANCE.  Write the exact source list beside the netlist.
#
#  Without this, the only record of what went into a netlist is the Genus log,
#  and logs get rotated, overwritten and archived away from the netlist they
#  describe.  On 2026-09-12 a netlist was built from rtl/cordic_rotation.v; the
#  patch that fixes that module landed the next day, the RTL sims picked it up
#  and passed, and `run_sim.sh syn` went on re-simulating the old netlist and
#  failing -- for three debugging cycles, including a full Conformal LEC whose
#  golden side read the PATCHED RTL against that PRE-PATCH netlist and duly
#  reported 2,100 non-equivalent flops in the CORDICs.  Every result was real;
#  the comparison was not.
#
#  asic/scripts/check_netlist_fresh.py reads this file and refuses to simulate
#  a netlist whose source list no longer matches run_genus.tcl.
# -----------------------------------------------------------------------------
if {[catch {
    set _mf [open asic/syn/out/srcs.manifest w]
    puts $_mf "# sources compiled into ${DESIGN}_syn.v"
    puts $_mf "# written [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}]"
    foreach _f [concat $ASIC_FILES $CORE_FILES] { puts $_mf $_f }
    close $_mf
    puts "  manifest : asic/syn/out/srcs.manifest ([llength [concat $ASIC_FILES $CORE_FILES]] files)"
} _m]} {
    puts "  WARNING: could not write asic/syn/out/srcs.manifest -- $_m"
    puts "           check_netlist_fresh.py will fall back to parsing the log."
}

#  ONE SDC PER ANALYSIS VIEW.  Plain `write_sdc` is refused outright once the
#  design is in MMMC --
#      Error : The 'write_sdc' command requires the '-view' option. [SDC-20]
#  -- and it is refused AFTER the redirect has already created the file, which
#  is why the 12 Sep run left a zero-byte cwss_m2_asic_top_syn.sdc that looked
#  like a written file.  gx_write_sdc writes AV_slow and AV_fast separately and
#  copies the setup view to the plain name.  See genus_compat.tcl.
gx_write_sdc asic/syn/out/${DESIGN}_syn

# =============================================================================
#  LOGICAL EQUIVALENCE DOFILE.
#
#  Zero-delay gate simulation is a LOGIC check, so a netlist that fails it is
#  not equivalent to the RTL and Conformal will say exactly where.  Genus
#  already wrote the golden side under fv/$DESIGN/ ; this writes the revised
#  side, so the pair can be run without re-synthesising:
#
#      lec -xl -nogui -dofile asic/syn/out/lec_rtl_vs_syn.do
#
#  Read the "Unmapped points" and "Non-equivalent" sections first.  A handful
#  of unmapped DFFs is normal (retiming, constant propagation); a NON-EQUIVALENT
#  compare point is the bug, and it names the flop.
# =============================================================================
set _lec_do asic/syn/out/lec_rtl_vs_syn.do
set _lec_ok 0
foreach _c [list \
        "write_do_lec -revised_design asic/syn/out/${DESIGN}_syn.v -logfile asic/syn/rpt/lec_rtl_vs_syn.log > $_lec_do" \
        "write_do_lec -revised_design asic/syn/out/${DESIGN}_syn.v > $_lec_do" \
        "write_do_lec > $_lec_do"] {
    if {![catch {uplevel #0 $_c} _m]} { set _lec_ok 1 ; break }
}
if {$_lec_ok && [file exists $_lec_do] && [file size $_lec_do] > 0} {
    puts "  lec do   : $_lec_do   (lec -xl -nogui -dofile $_lec_do)"
} else {
    puts "  (write_do_lec produced nothing -- $_m)"
    puts "   Equivalence can still be checked by hand; fv/$DESIGN/ holds the"
    puts "   golden side Genus wrote during syn_map."
}
unset -nocomplain _lec_do _lec_ok _c _m

#  -nonegchecks / -recrem / -edges are Innovus spellings and not every Genus
#  release takes them.  Try the full form, then plain write_sdf.
if {[catch {write_sdf -timescale ns -nonegchecks -recrem split -edges check_edge \
                > asic/syn/out/${DESIGN}_syn.sdf} m]} {
    puts "  (write_sdf: full option set rejected -- $m)"
    if {[catch {write_sdf -timescale ns > asic/syn/out/${DESIGN}_syn.sdf} m2]} {
        puts "  *** write_sdf failed: $m2"
    } else {
        puts "  SDF written with default options"
    }
}

if {[catch {write_design -innovus -base_name asic/syn/out/${DESIGN}} m]} {
    puts "  *** write_design -innovus failed: $m"
    puts "      Innovus can still be driven from the .v + .sdc above."
}

#  report_all.tcl now contains each report individually, so a spelling this
#  release does not take costs you that one file and not the other eleven.
#  This outer catch stays as the last net, but it should never fire again.
if {[catch {
        source asic/scripts/report_all.tcl
        report_stage syn asic/syn/rpt
    } m]} {
    puts "  *** reporting failed: $m"
    puts "      The netlist is safe.  Regenerate the whole report set without"
    puts "      re-running synthesis:"
    puts "          genus -f asic/syn/post_reports.tcl"
}

puts "\n================================================================"
puts " SYNTHESIS DONE"
puts "   netlist : asic/syn/out/${DESIGN}_syn.v"
puts "   reports : asic/syn/rpt/"
puts ""
puts " NEXT, IN ORDER -- do not skip step 1:"
puts "   1. sh asic/sim/run_sim.sh syn      post-synthesis gate-level sim"
puts "   2. innovus -files asic/pnr/run_innovus.tcl"
puts "================================================================\n"
exit
