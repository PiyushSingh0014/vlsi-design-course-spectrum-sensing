# =============================================================================
#  report_mem_manifest.tcl -- WHICH MEMORIES DOES THIS DESIGN ACTUALLY NEED?
#
#  Sourced by run_genus.tcl right after elaborate, while sram_1r1w is still
#  behavioural and every array is still visible.
#
#  You cannot answer this question by reading the RTL: the FFT's delay-line
#  depths come out of a generate loop over stage number, the widths grow
#  stage by stage, and BRAM_THRESH decides which ones exist at all.  Ask the
#  elaborated design instead.
#
#  The output is the shopping list for your memory compiler.  Generate exactly
#  these, then flip IMPL to "MACRO" in asic/rtl/sram_1r1w.v.
# =============================================================================
#  WHY THIS IS A PATTERN AND NOT AN EQUALITY.
#
#  The first version asked for `.module.name == sram_1r1w` and found nothing,
#  so this whole report printed "no sram_1r1w instances found" and the run went
#  on to synthesise for an hour and then die.  Genus name-mangles every
#  parameterised module at elaboration:
#
#      sram_1r1w_WIDTH21_DEPTH4095_AW12_OUT_REG1_SELF_CLR1
#      sram_1r1w_WIDTH16_DEPTH8192_AW13_OUT_REG0_SELF_CLR1
#
#  -- so the bare name never appears.  Match the prefix, and read the geometry
#  out of the mangled name, which is the one source that is always there
#  regardless of which .params attribute this Genus version exposes.
set mem_insts {}
foreach _q {insts hinsts} {
    if {[catch {set _r [get_db $_q -if {.module.name == sram_1r1w*}]}]} { continue }
    if {[llength $_r] > [llength $mem_insts]} { set mem_insts $_r }
}

if {[llength $mem_insts] == 0} {
    puts "\n  report_mem_manifest: no sram_1r1w instances found."
    puts "  Either the ASIC memory layer was not read, or IMPL is already MACRO."
    puts "  If neither is true, this query is wrong for your Genus version.  The"
    puts "  module names below are what it actually sees -- the memories are the"
    puts "  ones starting 'sram_1r1w':"
    catch {
        set _n 0
        foreach _m [lsort -unique [get_db modules .name]] {
            if {[string match "sram_1r1w*" $_m] || $_n < 12} {
                puts "      $_m" ; incr _n
            }
        }
    }
    return
}

array unset CFG
set total_bits 0
set unparsed 0
#  THE MANGLED NAME IS THE SOURCE, AND THE ONLY SOURCE.
#
#  The previous version tried `.module.params.WIDTH.value` first and fell back
#  to the name.  It worked, but Genus 21.14 has no `params` attribute on a
#  module and prints the failure even when Tcl catches it:
#
#      Error : Unrecognized attribute. [TUI-183] [get_db]
#            : 'params' is not a recognized attribute for object 'module'.
#
#  -- forty-four times, until the message cap.  A log full of red Errors next
#  to a report that is actually correct is how a real error gets missed.  The
#  name carries WIDTH and DEPTH in every Genus version, so just read the name.
foreach i $mem_insts {
    set mn ""
    catch {set mn [get_db $i .module.name]}
    if {![regexp {WIDTH(\d+)_DEPTH(\d+)} $mn -> w d]} { incr unparsed ; continue }
    set key "${d}x${w}"
    if {[info exists CFG($key)]} { incr CFG($key) } else { set CFG($key) 1 }
    incr total_bits [expr {$w * $d}]
}
if {$unparsed} { puts "  ($unparsed instance(s) had no readable WIDTH/DEPTH)" }

puts "\n================================================================"
puts " MEMORY MANIFEST -- generate exactly these"
puts "================================================================"
puts [format "  %-16s %6s %10s %12s" "DEPTH x WIDTH" "count" "bits each" "bits total"]
set macro_bits 0
set flop_bits  0
foreach key [lsort -command {apply {{a b} {
        expr {[lindex [split $a x] 0] * [lindex [split $a x] 1]
            - [lindex [split $b x] 0] * [lindex [split $b x] 1]}}}} \
        [array names CFG]] {
    lassign [split $key x] d w
    set each [expr {$d * $w}]
    set n    $CFG($key)
    set tot  [expr {$each * $n}]
    #  Under MIN_MACRO_BITS these stay behavioural, i.e. flip-flops.  Say so
    #  here rather than letting someone order a 127 x 32 macro by mistake.
    set kind [expr {$each >= 16384 ? "MACRO" : "flops"}]
    if {$kind eq "MACRO"} { incr macro_bits $tot } else { incr flop_bits $tot }
    puts [format "  %-16s %6d %10d %12d   %s" $key $n $each $tot $kind]
}

puts "----------------------------------------------------------------"
puts [format "  compiled macros : %10d bits  = %6.2f Mbit" $macro_bits [expr {$macro_bits/1.0e6}]]
puts [format "  left as flops   : %10d bits  = %6d flip-flops" $flop_bits $flop_bits]
puts [format "  total           : %10d bits" $total_bits]
puts ""
puts "  Rough 45 nm area, +-2x by library:"
puts [format "    macros ~ %5.2f mm^2   flops ~ %5.2f mm^2   sum ~ %5.2f mm^2" \
          [expr {$macro_bits * 0.30 / 1.0e6}] \
          [expr {$flop_bits  * 6.00 / 1.0e6}] \
          [expr {($macro_bits*0.30 + $flop_bits*6.00) / 1.0e6}]]
puts ""
puts "  Two-port, single clock, synchronous read, READ-OLD on collision."
puts "  Ask the compiler for depths rounded UP to a power of two: the FFT"
puts "  delay lines are 4095/2047/1023/... deep, one word short by design."
puts "================================================================\n"

#  The .rpt is what you put in the report and what you hand the memory
#  compiler, so it carries the whole table and the summary -- not a bare list
#  that has to be read next to the log to mean anything.
set fh [open asic/syn/rpt/mem_manifest.rpt w]
puts $fh "MEMORY MANIFEST -- [clock format [clock seconds]]"
puts $fh "design : $DESIGN"
puts $fh "source : elaborated netlist, [llength $mem_insts] sram_1r1w instances"
puts $fh ""
puts $fh [format "%-14s %6s %11s %13s  %s" \
              "DEPTHxWIDTH" "count" "bits_each" "bits_total" "kind"]
foreach key [lsort -command {apply {{a b} {
        expr {[lindex [split $a x] 0] * [lindex [split $a x] 1]
            - [lindex [split $b x] 0] * [lindex [split $b x] 1]}}}} \
        [array names CFG]] {
    lassign [split $key x] d w
    set each [expr {$d * $w}]
    puts $fh [format "%-14s %6d %11d %13d  %s" $key $CFG($key) $each \
                  [expr {$each * $CFG($key)}] \
                  [expr {$each >= 16384 ? "MACRO" : "flops"}]]
}
puts $fh [string repeat - 60]
puts $fh [format "compiled macros : %9d bits = %5.2f Mbit" $macro_bits [expr {$macro_bits/1.0e6}]]
puts $fh [format "left as flops   : %9d bits = %5d flip-flops" $flop_bits $flop_bits]
puts $fh [format "total           : %9d bits = %5.2f Mbit" $total_bits [expr {$total_bits/1.0e6}]]
puts $fh ""
puts $fh "Every macro: single clock, 1 write port, 1 read port, synchronous"
puts $fh "read, READ-OLD on collision.  Depths round UP to a power of two --"
puts $fh "the FFT delay lines are 4095/2047/1023 deep, one word short by design,"
puts $fh "so the top address of the macro is simply never used."
puts $fh ""
puts $fh "'flops' rows are below MIN_MACRO_BITS in asic/rtl/sram_1r1w.v and stay"
puts $fh "behavioural even under IMPL = MACRO: a 127x21 compiled SRAM is nearly"
puts $fh "all periphery and costs more area than the flip-flops it replaces."
close $fh
puts "  written: asic/syn/rpt/mem_manifest.rpt"
