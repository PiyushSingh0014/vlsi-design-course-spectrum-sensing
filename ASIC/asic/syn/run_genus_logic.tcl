# =============================================================================
#  run_genus_logic.tcl -- SYNTHESISE THE LOGIC.  MEMORIES ARE BLACK BOXES.
#
#      cd <repo root>
#      genus -f asic/syn/run_genus_logic.tcl -log asic/syn/log/genus_logic
#
#  WHAT THIS IS FOR.  You have no compiled SRAMs yet, so `IMPL = "BEHAV"` means
#  every array is flip-flops.  The run that died proved what that costs:
#
#      Total generic instances for partitioning: 4756184
#      MEM {curr: 21.1G, peak: 21.1G}   ... Killed        (machine has 15.2 GB)
#
#  About four fifths of those instances are the memories.  Black-boxing them
#  removes them from synthesis and leaves the part you can actually measure
#  today -- the FFT butterflies, the CORDICs, the CFAR, the CRT unit, the
#  control.  Expect roughly 0.9 M instances instead of 4.76 M, and a peak
#  well under 10 GB.
#
#  WHAT THE NUMBERS MEAN, AND WHAT THEY DO NOT.
#    * area  : the STANDARD-CELL area, with no memory.  Add the macro area from
#              the manifest to get a die estimate.  Say so when you quote it.
#    * timing: paths that start or end at a memory pin are NOT TIMED -- a black
#              box has no timing model.  Everything else is timed normally, and
#              with no LEF this is still wire-load models, so it is a screening
#              number, not signoff.
#
#  This script is a stepping stone.  The real run is run_genus.tcl, after the
#  macros exist and sram_1r1w.v's IMPL is "MACRO".
# =============================================================================
source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

file mkdir asic/syn/out asic/syn/rpt asic/syn/log

gx_set information_level 5

#  MEMORY DISCIPLINE.  The run that was killed had 8 super-threading servers,
#  each a separate process holding design state.  Two threads is plenty here
#  and keeps the peak on one machine.
gx_set auto_super_thread false
gx_set max_cpus_per_server 2

#  A black box is the POINT of this script, so do not error on one.  Every
#  black box that appears must be an sram_1r1w and nothing else -- the report
#  below checks that, because a black box you did not intend is a file that
#  did not get read.
gx_set hdl_error_on_blackbox false

#  CLOCK GATING IS SET BEFORE elaborate, ON PURPOSE.  Setting it afterwards
#  gets you
#      Warning : The 'lp_insert_clock_gating' attribute should be set before
#                elaboration. [POPT-104]
#  and the attribute is then ignored, so the clock-gating report comes back
#  empty and you conclude the design has no gating.  It has; you asked too
#  late.  Dynamic power is the headline number for this design -- the coset
#  scaling novelty IS clock gating -- so this line is not decoration.
gx_set lp_insert_clock_gating true
if {[llength $CLKGATE_CELLS]} { gx_set lp_clock_gating_cell $CLKGATE_CELLS }
#  lp_clock_gating_style / lp_clock_gating_min_flops are NOT attributes in
#  Genus 21.14 -- they come back as
#      Error : <Start> word is not recognized. [TUI-182]
#  which gx_set catches and reports.  No loss: the defaults are latch-based
#  gating with a minimum of 3 flops, which is what those lines were asking for.

gx_search_paths [list $GSCLIB] {./rtl ./asic/rtl ./asic/patches}
gx_read_libs [list $LIB_SLOW]
puts "  library: [file tail $LIB_SLOW]  (0.9 V, 125 C -- the setup corner)"

# ---- read list.  ONE LINE DIFFERENT FROM THE OTHER SCRIPTS ------------------
#  sram_1r1w_bbox.v replaces sram_1r1w.v.  Reading BOTH would define the module
#  twice and Genus would keep whichever came last, silently.
set ASIC_FILES {
    asic/rtl/sram_1r1w_bbox.v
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
set SHADOWED {xilinx_simple_dual_port_2_clock_ram.v von_mises_rom.v
              vector_accumulator.v phase_diff_engine.v psd_accumulator.v
              cordic.v cordic_vectoring.v twiddle_rom.v
              cordic_rotation.v cordic_vectoring_two.v
              adc_replay.v}
set CORE_FILES {}
foreach f [lsort [glob rtl/*.v]] {
    if {[lsearch -exact $SHADOWED [file tail $f]] < 0} { lappend CORE_FILES $f }
}
puts "  reading [llength $ASIC_FILES] ASIC + [llength $CORE_FILES] core files"
puts "  memories are BLACK BOXES (asic/rtl/sram_1r1w_bbox.v)"
gx_read_hdl [concat $ASIC_FILES $CORE_FILES]

elaborate $DESIGN
puts "\n  elaborated $DESIGN"

check_design -unresolved > asic/syn/rpt/logic_00_check.rpt
puts "  check_design -> asic/syn/rpt/logic_00_check.rpt"
puts "  ^ every unresolved module in there must be sram_1r1w*.  Anything else"
puts "    is a file that did not get read, and Genus will happily synthesise"
puts "    around the hole and hand you a netlist that is missing a block."

# ---- constrain --------------------------------------------------------------
create_clock -name $CLK_NAME -period $CLK_PERIOD [get_ports $CLK_PORT]
set_clock_uncertainty $CLK_UNC_PRE_CTS [get_clocks $CLK_NAME]
set_false_path -from [get_ports arst_n]
set_input_delay  -clock $CLK_NAME [expr {0.30 * $CLK_PERIOD}] \
    [get_ports {din_r_1[*] din_i_1[*] din_r_2[*] din_i_2[*]}]
set_output_delay -clock $CLK_NAME [expr {0.50 * $CLK_PERIOD}] [all_outputs]
set_max_transition $MAX_TRAN [current_design]

#  EFFORT.  Change this one word if the run is too slow or runs out of memory.
#  "low" screens the design in a fraction of the time and gets area within
#  roughly 10-15 %; "medium" is the number worth quoting.  Even without the
#  memories this is still several hundred thousand instances, so medium is an
#  overnight job on a 6-core machine.
set EFFORT medium
gx_set syn_generic_effort $EFFORT
gx_set syn_map_effort     $EFFORT
puts "  effort: $EFFORT"

syn_generic

#  Mapped leaf cells exist only after syn_map -- doing this after elaborate is
#  what threw TUI-210 and killed an earlier run.  See gx_preserve.
syn_map
gx_preserve *u_rst_sync* "reset synchroniser"

#  CHECKPOINT.  Write the netlist and the area report BEFORE syn_opt.
#
#  syn_opt is the longest and hungriest step, and this machine has already
#  shown it will hit the OOM killer.  If it dies here you still have a mapped
#  netlist and a real gate count instead of nothing -- which is exactly what
#  the run that was killed left behind.
write_hdl                   > asic/syn/out/${DESIGN}_logic_premap.v
report area                 > asic/syn/rpt/logic_05_area_after_map.rpt
report gates                > asic/syn/rpt/logic_06_gates_after_map.rpt
puts "\n  CHECKPOINT after syn_map -- netlist and area already written."
puts "  If syn_opt dies, asic/syn/rpt/logic_05_area_after_map.rpt is real."

syn_opt

write_hdl > asic/syn/out/${DESIGN}_logic.v
report timing -max_paths 10 > asic/syn/rpt/logic_10_timing.rpt
report area                 > asic/syn/rpt/logic_20_area.rpt
report gates                > asic/syn/rpt/logic_21_gates.rpt
report clock_gating         > asic/syn/rpt/logic_40_clock_gating.rpt
report power                > asic/syn/rpt/logic_50_power.rpt

puts "\n================================================================"
puts " LOGIC-ONLY SYNTHESIS DONE"
puts "   netlist : asic/syn/out/${DESIGN}_logic.v   (memories are black boxes)"
puts "   reports : asic/syn/rpt/logic_*.rpt"
puts ""
puts " QUOTE THIS AS: standard-cell area and screening timing for the LOGIC,"
puts " wire-load models, memories excluded.  It is a real result as long as"
puts " you say what it is.  For a die estimate add TWO things from"
puts " asic/syn/rpt/mem_manifest.rpt:"
puts "    * the compiled macro area (the MACRO rows)"
puts "    * the flop rows -- 511x21, 255x21, 127x21, 12 arrays, 75,012 bits."
puts "      Those stay behavioural even under IMPL = MACRO, so they ARE part"
puts "      of the standard-cell area in the real build.  This pass black-boxes"
puts "      them along with the rest, so it is short by that much."
puts ""
puts " Checks:  grep ELABUTL-125 asic/syn/log/genus_logic.log   (must be EMPTY)"
puts "          cat asic/syn/rpt/logic_00_check.rpt             (only sram_1r1w*)"
puts "================================================================\n"
exit
