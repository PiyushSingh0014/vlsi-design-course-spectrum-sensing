# =============================================================================
#  run_genus_simple.tcl -- START HERE.
#
#      cd <repo root>
#      genus -f asic/syn/run_genus_simple.tcl -log asic/syn/log/genus_simple
#
#  This is your own script 3.tcl grown up: ONE library, ONE corner, no MMMC, no
#  physical LEF.  It exists so that the first time you synthesise 6,000 lines of
#  RTL you are debugging the DESIGN, not the flow.  It will tell you, in about
#  the time it takes to get a coffee:
#
#     * does the ASIC RTL elaborate at all
#     * is anything a black box (= a file that did not get read)
#     * WHAT MEMORIES DOES IT NEED -- the manifest, which is the thing you
#       cannot get any other way and which gates everything after it
#     * roughly how big and how fast
#
#  What it deliberately does NOT do: multi-corner, physical-aware synthesis, or
#  anything you would quote in a thesis.  Those live in run_genus.tcl, and the
#  numbers from THIS script are not signoff numbers -- with no LEF, Genus is
#  using wire-load models, which on a 2 mm^2 die with a dozen SRAMs in the
#  middle are not off by a few percent, they are off by a factor.
# =============================================================================
source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

file mkdir asic/syn/out asic/syn/rpt asic/syn/log

gx_set information_level 7

#  MEMORY DISCIPLINE.  Genus auto-launches one super-threading server per CPU
#  and each is a separate process holding design state; the run that was killed
#  had 8 of them.  Two is plenty for this pass.
gx_set auto_super_thread false
gx_set max_cpus_per_server 2

#  CLOCK GATING MUST BE SET BEFORE elaborate.  Setting it after gets you
#      Warning : The 'lp_insert_clock_gating' attribute should be set before
#                elaboration. [POPT-104]
#  and it is then IGNORED -- the clock-gating report comes back empty and you
#  conclude the design has no gating.  On this design that matters more than
#  usual: Dynamic Coset Scaling IS clock gating, and it is one of the four
#  novelties you are claiming.
gx_set lp_insert_clock_gating true
if {[llength $CLKGATE_CELLS]} { gx_set lp_clock_gating_cell $CLKGATE_CELLS }
#  lp_clock_gating_style and lp_clock_gating_min_flops do NOT exist in Genus
#  21.14 -- they return
#      Error : <Start> word is not recognized. [TUI-182]
#  gx_set catches that and carries on.  Nothing is lost: latch-based gating
#  with a 3-flop minimum is already the default, which is what they asked for.

gx_search_paths [list $GSCLIB] {./rtl ./asic/rtl ./asic/patches}

#  Setup is the slow corner.  Synthesising against the FAST library -- which is
#  what script 3.tcl did -- optimises for the corner that cannot fail.
gx_read_libs [list $LIB_SLOW]
puts "  library: [file tail $LIB_SLOW]  (0.9 V, 125 C -- the setup corner)"

#  THREE LIBRARY MESSAGES ARE EXPECTED HERE.  Do not chase them:
#
#   LBR-9   "Library cell 'ANTENNA' must have an output pin"
#           ANTENNA is a protection DIODE -- pins A, VDD, VSS and no output by
#           design.  Genus marks it unusable, which is correct: it is inserted
#           by Innovus during antenna fixing, never by synthesis.
#
#   LBR-518 / LBR-41  "no function at pin 'Y' for cell 'HOLDX1'"
#           HOLDX1 is a BUS KEEPER, not a buffer.  No input, so no function to
#           declare.  Genus treats it as a timing model and will not map to it,
#           which is also correct -- and it is why it is kept out of
#           HOLD_FIX_CELLS in lib_setup.tcl.
#
#   VLOGPT-506  "Unused attribute 'use_dsp' / 'ram_style' / 'dont_touch'"
#           Xilinx synthesis attributes.  Genus has no DSP48 and no block RAM
#           to steer, so it ignores them.  Harmless -- and they stay in the RTL
#           because the FPGA build still needs them.

# ---- read, in the order that makes asic/ shadow rtl/ ------------------------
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
#  cordic.v / cordic_vectoring.v / twiddle_rom.v joined this list because each
#  held a CONSTANT TABLE that was filled by an `initial` block and never written
#  again.  Vivado turns that into a LUT/FF/BRAM INIT string; Genus ignores it
#  and leaves the table undriven, i.e. constant zero, i.e. an FFT with no
#  twiddles and a phase detector that always reads zero -- and it simulates
#  perfectly, because RTL simulation runs `initial`.  The tell is
#      Warning : Undriven signal detected. [ELABUTL-125]
#  which is why the banner at the end of this script tells you to grep for it.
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
gx_read_hdl [concat $ASIC_FILES $CORE_FILES]

elaborate $DESIGN

#  THE RESET SYNCHRONISER IS PROTECTED AFTER syn_map, NOT HERE.  Straight after
#  elaborate nothing is a mapped leaf cell yet, and `preserve`/`dont_touch`
#  applies to nothing else -- see gx_preserve in asic/scripts/genus_compat.tcl
#  for the TUI-210 this used to throw.

#  A black box is almost always a file that did not get read, and Genus will
#  synthesise around it and hand you a netlist with a hole in it.
check_design -unresolved > asic/syn/rpt/simple_00_check.rpt
puts "  check_design -> asic/syn/rpt/simple_00_check.rpt"

# ---- the memory manifest: the reason to run this script ---------------------
source asic/scripts/report_mem_manifest.tcl

# =============================================================================
#  THE GATE.  DO NOT REMOVE THIS TO "JUST SEE WHAT HAPPENS".
#
#  With no compiled macros, sram_1r1w is IMPL = "BEHAV", which means every
#  array in the design is a flip-flop array plus a read mux.  Synthesising that
#  is not a smaller version of the real run.  It is a different design, and on
#  the real numbers it does not finish:
#
#      Total generic instances for partitioning: 4756184
#      ... MEM {curr: 21.1G, peak: 21.1G} ... Killed     (machine has 15.2 GB)
#
#  Roughly four fifths of those instances are the memories -- 18 partitions of
#  158,608 are the 8192 x 16 arrays, 2 of 256,976 are the 8192 x 28 PSD array.
#  An hour of runtime, and then the OOM killer, for an area number that would
#  have been meaningless anyway.
#
#  So: if there are no macros, stop here.  You already have the thing this
#  script exists to produce.
# =============================================================================
if {![llength [glob -nocomplain $SRAM_HOME/lib/*.lib]]} {
    puts "\n================================================================"
    puts " STOPPING BEFORE SYNTHESIS -- and this is the correct outcome."
    puts ""
    puts "   asic/syn/rpt/mem_manifest.rpt   <- written.  This is what you"
    puts "                                      came for."
    puts ""
    puts " No compiled SRAM found in $SRAM_HOME/lib, so every array in the"
    puts " design is still flip-flops.  Synthesising 3.16 Mbit of memory as"
    puts " flops needs about 21 GB and produces a number that describes a chip"
    puts " nobody is building."
    puts ""
    puts " NEXT, in order:"
    puts "   1. generate the macros in the manifest -> $SRAM_HOME/{lib,lef,gds}"
    puts "   2. set IMPL = \"MACRO\" in asic/rtl/sram_1r1w.v"
    puts "   3. genus -f asic/syn/run_genus.tcl -log asic/syn/log/genus"
    puts ""
    puts " If you want an area and timing number BEFORE the macros exist:"
    puts "   genus -f asic/syn/run_genus_logic.tcl -log asic/syn/log/genus_logic"
    puts " -- same design, memories black-boxed, about 0.9 M instances instead"
    puts " of 4.76 M.  It measures the logic and says so."
    puts ""
    puts " One grep either way:"
    puts "     grep ELABUTL-125 asic/syn/log/genus_simple.log   (must be EMPTY)"
    puts "================================================================\n"
    exit
}

# ---- constrain and map ------------------------------------------------------
create_clock -name $CLK_NAME -period $CLK_PERIOD [get_ports $CLK_PORT]
set_clock_uncertainty $CLK_UNC_PRE_CTS [get_clocks $CLK_NAME]
set_false_path -from [get_ports arst_n]
set_input_delay  -clock $CLK_NAME [expr {0.30 * $CLK_PERIOD}] \
    [get_ports {din_r_1[*] din_i_1[*] din_r_2[*] din_i_2[*]}]
set_output_delay -clock $CLK_NAME [expr {0.50 * $CLK_PERIOD}] [all_outputs]
set_max_transition $MAX_TRAN [current_design]

gx_set syn_generic_effort medium
gx_set syn_map_effort medium

syn_generic
syn_map

#  NOW the flops exist as library cells, so they can be preserved.  Merging or
#  retiming the three stages of a reset synchroniser is the one optimisation
#  that quietly turns it back into the metastability hazard it was built to
#  remove.  (* dont_touch *) in the RTL is a Xilinx attribute -- Genus prints
#  "Unused attribute [VLOGPT-506]" and ignores it -- so say it again here, in
#  the tool's own language.
gx_preserve *u_rst_sync* "reset synchroniser"

syn_opt

write_hdl > asic/syn/out/${DESIGN}_simple.v
report timing -max_paths 10 > asic/syn/rpt/simple_10_timing.rpt
report area                 > asic/syn/rpt/simple_20_area.rpt
report gates                > asic/syn/rpt/simple_21_gates.rpt
report clock_gating         > asic/syn/rpt/simple_40_clock_gating.rpt

puts "\n================================================================"
puts " FIRST-PASS SYNTHESIS DONE   (wire-load models -- NOT signoff)"
puts "   netlist : asic/syn/out/${DESIGN}_simple.v"
puts "   reports : asic/syn/rpt/simple_*.rpt"
puts ""
puts " Read asic/syn/rpt/mem_manifest.rpt -- that list is your order for the"
puts " memory compiler, and nothing else can proceed until those macros exist."
puts ""
puts " THEN RUN THIS ONE GREP ON THE LOG, before you trust any number above:"
puts "     grep ELABUTL-125 asic/syn/log/genus_simple.log"
puts " It must come back EMPTY.  Every hit is a signal with no driver, which"
puts " synthesises to a constant and makes the netlist disagree with the"
puts " simulation that passed.  On this design that has meant, every time, a"
puts " constant table written by an `initial` block -- free on Xilinx, invisible"
puts " to Genus.  rot[] in the CORDICs, tw_tab[] in twiddle_rom and rom_data[]"
puts " in von_mises_rom were all this; all three are fixed in asic/patches and"
puts " asic/rtl.  A NEW one means a file you edited went back to the FPGA idiom."
puts "================================================================\n"
exit
