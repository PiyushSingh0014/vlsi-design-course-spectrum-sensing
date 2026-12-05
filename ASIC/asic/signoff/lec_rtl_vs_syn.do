tclmode
# ===========================================================================
#  lec_rtl_vs_syn.do -- Conformal LEC: the RTL vs the SYNTHESISED NETLIST.
#
#      lec -xl -nogui -dofile asic/signoff/lec_rtl_vs_syn.do
#
#  tclmode MUST BE LINE 1.  Before it Conformal is in native mode, where `#`
#  is not a comment and the run aborts on the first header line.
#
#  WHY THIS EXISTS.  Post-synthesis GLS is ZERO DELAY, so a failure there is a
#  LOGIC difference, not timing.  The bisect is already done:
#
#      sh asic/sim/run_sim.sh rtl        5 of 5   (IMPL = BEHAV)
#      sh asic/sim/run_sim.sh rtlmacro   5 of 5   (IMPL = MACRO -- what Genus reads)
#      sh asic/sim/run_sim.sh syn        0 of 5   (the netlist built from it)
#
#  Same RTL, same memories, same testbench.  The netlist is not equivalent to
#  the RTL it was built from, and this says WHERE.
#
#  PROVENANCE.  The golden side below -- libraries, black boxes, defines,
#  naming style, search paths and the file list -- is lifted VERBATIM from the
#  dofile Genus itself wrote during this run:
#      fv/cwss_m2_asic_top/rtl_to_fv_map.do
#  Only the REVISED side is changed, from Genus's intermediate (fv_map) to the
#  real netlist.  So the option spellings are known-good for this Conformal and
#  this design instead of guessed at.
#
#  Run Genus's own dofile too -- the two answer different questions:
#      rtl_to_fv_map.do   RTL == Genus's intermediate?  fails -> early (elaboration/generic)
#      this one           RTL == final netlist?         fails -> the bug, named
#
#  NOTE the golden list has 35 files, not the 36 in rtl.f.  Genus drops
#  asic/patches/twiddle_rom.v because this build has TW_ROM = 0 -- the twiddle
#  factors come from the CORDIC generator (G_TW_CORDIC.cordic_8192), so the ROM
#  is never instantiated.  Simulating a module that is not in the design is
#  harmless; comparing one is not.
# ===========================================================================

catch {set_dofile_abort continue}
catch {set_screen_display -noprogress}
catch {set_log_file asic/signoff/lec_rtl_vs_syn.log -replace}

proc attempt {label args} {
    set last "no spelling supplied"
    foreach c $args {
        if {![catch {uplevel #0 $c} m]} { puts "  ok    $label" ; return 1 }
        set last $m
    }
    puts "  --    $label : skipped, not supported here"
    puts "        last error: $last"
    return 0
}
proc must {label args} {
    set last "no spelling supplied"
    foreach c $args {
        if {![catch {uplevel #0 $c} m]} { puts "  ok    $label" ; return 1 }
        puts "\n  ****  $label FAILED -- every spelling rejected."
        puts "  ****  last error: $m"
        puts "  ****  The comparison cannot continue without this step.\n"
        return 0
    }
}

puts "\n---- setup (Genus's own settings) ----"
catch {set_system_mode setup}

#  boothrca: the CMULT3 Karatsuba multipliers are the biggest datapath in this
#  design.  Genus sets this so LEC models multipliers the way the synthesised
#  gates do; without it a CORRECT multiplier can compare as non-equivalent and
#  send you hunting a bug that is not there.
attempt "multiplier implementation"   {set_multiplier_implementation boothrca -both}
attempt "undefined cells -> black box" {set_undefined_cell black_box -noascend -both}

#  The SRAM macros are black-boxed on BOTH sides: the same instances appear in
#  each, so comparing through them proves nothing and costs a great deal.  Their
#  PINS become compare points, which is what we want -- a difference in the
#  write enable or the address logic shows up right there.
attempt "black-box the SRAM macros" {add_notranslate_modules -library -both SRAM2P_512X21 SRAM2P_256X21 SRAM2P_2048X21 SRAM2P_1024X21 SRAM2P_4096X21 SRAM2P_8192X28 SRAM2P_8192X16}

catch {add_search_path cadence_files -library -both}
must "read libraries" \
    {read_library -liberty -both cadence_files/slow_vdd1v0_basicCells.lib sram_macros/lib/sram_macros_slow.lib} \
    {read_library -liberty -both cadence_files/slow_vdd1v0_basicCells.lib}

attempt "undriven golden signals -> 0" {set_undriven_signal 0 -golden}
#  Genus preserved the RTL names in the netlist; this is what lets flops map.
attempt "genus naming style"           {set_naming_style genus -golden}

puts "\n---- golden : the RTL, exactly as Genus read it ----"
catch {delete_search_path -all -design -golden}
catch {add_search_path ./rtl ./asic/rtl ./asic/patches -design -golden}
#  -define SRAM_MACRO picks IMPL = "MACRO" (the compiled macros).  Without it
#  sram_1r1w.v defaults to "BEHAV" and you compare a DIFFERENT design -- the
#  exact gap that let this bug reach a netlist.  -define SYNTHESIS and -sv09
#  are Genus's too; do not drop either.
must "read golden RTL" {read_design -enumconstraint -define SRAM_MACRO -define SYNTHESIS  -merge bbox -golden -lastmod -noelab -sv09  asic/rtl/sram_1r1w.v asic/rtl/xilinx_simple_dual_port_2_clock_ram.v asic/rtl/von_mises_rom.v asic/rtl/reset_sync.v asic/patches/vector_accumulator.v asic/patches/phase_diff_engine.v asic/patches/psd_accumulator.v asic/patches/cordic.v asic/patches/cordic_vectoring.v asic/patches/cordic_rotation.v asic/patches/cordic_vectoring_two.v asic/rtl/cwss_m2_asic_top.v rtl/bf2i.v rtl/bf2ii.v rtl/crt_disambiguation_unit.v rtl/cwss_frontend.v rtl/cwss_m2_system_top.v rtl/cwss_node_top.v rtl/dynamic_coset_fsm.v rtl/final_decision_unit.v rtl/median_estimator_m2.v rtl/median_unit_batcher.v rtl/mult_r22sdf.v rtl/noise_floor_tracker.v rtl/phase_zone_ladder.v rtl/polar_converter.v rtl/psd_energy.v rtl/pu_detection_unit.v rtl/r22sdf_4096pt.v rtl/r22sdf_4pt.v rtl/r22sdf_8192pt.v rtl/r22sdf_mod.v rtl/recip_rom.v rtl/reporting_channel.v rtl/twiddle_mod.v}
must "elaborate golden" \
    {elaborate_design -golden -root {cwss_m2_asic_top} -rootonly} \
    {elaborate_design -golden -root {cwss_m2_asic_top}}

puts "\n---- revised : the synthesised netlist ----"
must "read revised netlist" \
    {read_design -verilog -revised -lastmod -noelab asic/syn/out/cwss_m2_asic_top_syn.v} \
    {read_design -verilog95 -revised -lastmod -noelab asic/syn/out/cwss_m2_asic_top_syn.v} \
    {read_design -revised -lastmod -noelab asic/syn/out/cwss_m2_asic_top_syn.v}
must "elaborate revised" {elaborate_design -revised -root {cwss_m2_asic_top}}

attempt "uniquify golden"  {uniquify -all -nolib -golden}
attempt "design data"      {report_design_data}
attempt "black box report" {report_black_box}
attempt "auto analysis"    {set_analyze_option -auto -report_map} {set_analyze_option -auto}

puts "\n---- compare ----"
must "enter lec mode"     {set_system_mode lec}
attempt "map key points"  {map_key_points}
must "add compare points" {add_compared_points -all}
must "compare"            {compare}

puts "\n================ READ THESE, IN THIS ORDER ================"
puts " 1. NON-EQUIVALENT points -- this is the bug.  Each line names a"
puts "    flop or an output; one or two localise it at once."
puts " 2. UNMAPPED points -- a few hundred is expected (Genus deleted"
puts "    4,589 unobservable flops this run, GLO-32 in the syn log)."
puts "    Thousands means the MAPPING is wrong, and nothing about"
puts "    equivalence can be believed until that is fixed first."
puts " 3. ABORTED points -- too hard to decide, usually deep datapath."
puts "    Aborted is NOT a pass."
puts " 4. All equivalent -> the netlist is fine and the difference is in"
puts "    the gate SIMULATION instead: cell models, or the testbench's"
puts "    view of the ungrouped hierarchy."
puts "==========================================================\n"

attempt "verification summary"  {report_verification} {report_verification -summary}
attempt "non-equivalent points" {report_compare_data -noneq} {report_compare_data -class noneq}
attempt "unmapped summary"      {report_unmapped_points -summary}
attempt "unmapped detail"       {report_unmapped_points -notmapped}

catch {
    puts "\n  compare points  : [get_compare_points -count]"
    puts "  NON-equivalent  : [get_compare_points -NONequivalent -count]"
    puts "  aborted         : [get_compare_points -abort -count]"
    puts "  unknown         : [get_compare_points -unknown -count]"
}
attempt "write non-equivalent list" \
    {write_compared_points asic/signoff/lec_noneq.tcl -class noneq -tclmode -replace}

puts "\n  full log: asic/signoff/lec_rtl_vs_syn.log\n"
if {[catch {exit -force}]} { catch {quit -force} ; exit 0 }
