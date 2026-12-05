# =============================================================================
#  run_manifest.tcl -- ELABORATE, PRINT THE MEMORY MANIFEST, STOP.
#
#      cd <repo root>
#      genus -f asic/syn/run_manifest.tcl -log asic/syn/log/genus_manifest
#
#  About 12 minutes and about 13 GB.  It does not synthesise anything, because
#  the manifest does not need synthesis -- it needs the elaborated design, and
#  that is finished long before syn_generic starts.
#
#  THIS EXISTS BECAUSE THE COMBINED SCRIPT DIED.  run_genus_simple.tcl printed
#  the manifest and then went on to syn_generic, which on a machine with 15.2 GB
#  of RAM ended as:
#
#      Total generic instances for partitioning: 4756184
#      ...
#      Done creating partition netlists.  MEM {curr: 21.1G, peak: 21.1G}
#      Start budgeting timing for partitions.
#      Killed
#
#  `Killed` with no Genus error is the Linux OOM killer, not a tool failure.
#  Roughly four fifths of those 4.76 M instances are the memories: with
#  IMPL = "BEHAV" every array is flip-flops plus a read mux, so the 8192 x 16
#  arrays land as 18 partitions of 158,608 and the PSD array as 2 of 256,976.
#  Synthesising those is not a rehearsal for the real run -- it is a different
#  design, and it costs the run.
#
#  ORDER OF WORK FROM HERE:
#     1. this script            -> asic/syn/rpt/mem_manifest.rpt
#     2. generate those macros  -> sram_macros/{lib,lef,gds}
#     3. run_genus_logic.tcl    -> area/timing of the LOGIC, memories black-boxed
#        (optional, if you want a number before the macros exist)
#     4. sram_1r1w.v IMPL -> "MACRO", then run_genus.tcl for the real thing
# =============================================================================
source asic/setup/lib_setup.tcl
source asic/scripts/genus_compat.tcl

file mkdir asic/syn/out asic/syn/rpt asic/syn/log

#  information_level 7 is what makes the log readable when something goes
#  wrong.  It also makes it enormous.  For this pass that is a fair trade.
gx_set information_level 7

#  Do NOT let Genus start super-threading servers for this pass.  There is no
#  optimisation to parallelise and each server is another process holding a
#  copy of the design.  The run that died had launched 8 of them.
gx_set auto_super_thread false
gx_set max_cpus_per_server 1

gx_search_paths [list $GSCLIB] {./rtl ./asic/rtl ./asic/patches}
gx_read_libs [list $LIB_SLOW]
puts "  library: [file tail $LIB_SLOW]  (0.9 V, 125 C -- the setup corner)"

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
puts "\n  elaborated $DESIGN"

check_design -unresolved > asic/syn/rpt/manifest_00_check.rpt
puts "  check_design -> asic/syn/rpt/manifest_00_check.rpt"

# ---- the only reason this script exists -------------------------------------
source asic/scripts/report_mem_manifest.tcl

puts "\n================================================================"
puts " MANIFEST PASS DONE.  Nothing was synthesised, on purpose."
puts ""
puts "   asic/syn/rpt/mem_manifest.rpt   <- the order list"
puts ""
puts " Two greps on the log before you trust it:"
puts "     grep ELABUTL-125 asic/syn/log/genus_manifest.log   (must be EMPTY)"
puts "     grep -c 'sram_1r1w_WIDTH' asic/syn/log/genus_manifest.log"
puts ""
puts " The first catches a constant table with no driver -- a table written"
puts " with `initial`, which is free on Xilinx and invisible to Genus.  The"
puts " second is a sanity count of the memory variants that elaborated."
puts "================================================================\n"
exit
