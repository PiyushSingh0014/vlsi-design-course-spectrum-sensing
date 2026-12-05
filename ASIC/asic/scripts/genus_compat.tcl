# =============================================================================
#  genus_compat.tcl -- run the same flow on legacy Genus and on Stylus.
#
#  Your working script (script 3.tcl) uses
#        set_attribute lib_search_path ...
#        set_attribute library fast_vdd1v0_basicCells.lib
#  which is the LEGACY Genus command set.  Newer Genus installs default to the
#  Stylus common UI, where the same things are
#        set_db init_lib_search_path ...
#        read_libs ...
#  and set_attribute may not exist at all.
#
#  Rather than guess which one your lab has, detect it.  Everything downstream
#  calls the four procs below and works either way.
# =============================================================================

proc gx_stylus {} { return [expr {[llength [info commands set_db]] > 0}] }

proc gx_mode {} { return [expr {[gx_stylus] ? "Stylus (set_db)" : "legacy (set_attribute)"}] }

# --- set a plain attribute ---------------------------------------------------
proc gx_set {name value} {
    if {[gx_stylus]} {
        if {[catch {set_db $name $value} m]} {
            puts "  (gx_set: set_db $name failed -- $m)"
        }
    } else {
        if {[catch {set_attribute $name $value} m]} {
            puts "  (gx_set: set_attribute $name failed -- $m)"
        }
    }
}

# --- search paths ------------------------------------------------------------
proc gx_search_paths {libdir hdldirs} {
    if {[gx_stylus]} {
        set_db init_lib_search_path $libdir
        set_db init_hdl_search_path $hdldirs
    } else {
        set_attribute lib_search_path $libdir
        set_attribute hdl_search_path $hdldirs
    }
}

# --- read timing libraries (single-corner path) ------------------------------
proc gx_read_libs {libs} {
    if {[gx_stylus]} {
        read_libs $libs
    } else {
        set_attribute library $libs
    }
}

# --- read HDL ----------------------------------------------------------------
#
#  -sv, NOT -v2001.  The design is Verilog-2001 with a handful of SystemVerilog
#  spellings that Xcelium accepts silently and Genus does not:
#
#      rtl/noise_floor_tracker.v:153   localparam MCW = 5;
#      rtl/phase_zone_ladder.v:73-74   localparam signed [...] ZONE_MAX ...
#
#  -- `localparam` declared INSIDE a generate scope.  Under -v2001 Genus says
#      Error: SystemVerilog feature. [VLOGPT-9]
#      The design must be read in with 'read_hdl -sv'.
#  and it means it.  -sv reads Verilog-2001 perfectly well, so there is no
#  downside; the rest of the design is unaffected.
#
#  AND NO CATCH-AND-RETRY.  The previous version caught the failure and re-read
#  the ENTIRE file list, which is why the log filled with hundreds of
#  "Replacing previously read Verilog description" warnings -- every module got
#  read twice.  Reading a design twice is not a recovery, it is a second chance
#  to pick the wrong copy.  Get the mode right the first time and let a real
#  failure be a real failure.
proc gx_read_hdl {files {defines {}}} {
    #  -sv, not -v2001: several files declare `localparam` inside a generate
    #  scope, which -v2001 rejects outright (VLOGPT-9).
    #
    #  `defines` carries preprocessor symbols, and there is exactly one that
    #  matters:  SRAM_MACRO  switches sram_1r1w from the behavioural array to
    #  the compiled macros.  It is a define and not a parameter because IMPL
    #  lives four levels down the hierarchy, where `elaborate -parameters`
    #  cannot reach it.
    if {![llength $defines]} {
        read_hdl -sv $files
        return
    }
    puts "  read_hdl defines: $defines"

    #  TRY BOTH -define SPELLINGS, AND NEVER FALL BACK TO NO DEFINE.
    #
    #  If SRAM_MACRO does not reach the preprocessor, sram_1r1w's IMPL stays
    #  "BEHAV", 3.49 Mbit of memory becomes ~3.5 million flip-flops, and the run
    #  climbs to 21.1 GB on a 15.2 GB machine before the OOM killer takes it --
    #  an hour in, with nothing in the log that names the cause.  A silent
    #  fallback here would be the most expensive kind of convenience, so this
    #  raises instead.
    #  Built with foreach, not lmap: lmap needs Tcl 8.6 and there is no reason
    #  to make this depend on the interpreter version.
    set with_values {}
    foreach d $defines { lappend with_values "${d}=1" }

    set msgs {}
    foreach form [list $defines $with_values] {
        if {![catch {read_hdl -sv -define $form $files} m]} { return }
        lappend msgs "      -define {$form} -> $m"
    }
    error "read_hdl rejected every -define spelling:\n[join $msgs \n]\n\
  Do NOT work around this by dropping the define: without SRAM_MACRO the\n\
  memories elaborate as flip-flops and the run will be OOM-killed."
}

# --- preserve a reset synchroniser -------------------------------------------
#
#  CALL THIS AFTER syn_map, NEVER AFTER elaborate.
#
#  `preserve` (spelled `dont_touch` in some scripts -- same attribute) applies
#  only to a MAPPED LEAF instance.  Straight after elaborate every instance is
#  either hierarchical or an unmapped generic cell, and Genus refuses both:
#
#      Error : Cannot preserve unmapped leaf instance. [TUI-210]
#            : Cannot preserve the instance
#              'inst:cwss_m2_asic_top/u_rst_sync/sync_q_reg[0]' to 'true'
#              because it is not a mapped leaf instance.
#      Warning : The attribute is not applicable to the object. [TUI-67]
#
#  -- and, because that is an Error and not a Warning, it takes the whole run
#  down before the memory manifest is ever written.
#
#  Two further rules this proc follows:
#
#   1. ONE INSTANCE PER set_db.  Handing set_db a list means one bad object
#      fails the whole command.  Per-instance, the hierarchical parent simply
#      declines and the three flops underneath it still get marked.
#
#   2. INSIDE catch.  Protecting a synchroniser is worth doing and is not worth
#      losing a two-hour run over.  If the tool will not do it, say so and
#      carry on -- `set_false_path -from` on the async reset and the fact that
#      the three flops have different D inputs (so there is nothing to merge)
#      are already doing most of the work.
#
proc gx_preserve {pattern {label "instances"}} {
    if {![gx_stylus]} {
        if {[catch {set_attribute preserve true [find / -inst $pattern]} m]} {
            puts "  (gx_preserve: legacy set_attribute declined -- $m)"
        } else {
            puts "  $label preserved (legacy)"
        }
        return
    }
    set kept 0
    set skipped 0
    if {[catch {set objs [get_db insts -if ".name == $pattern"]} m]} {
        puts "  (gx_preserve: get_db insts failed -- $m)"
        return
    }
    foreach i $objs {
        if {[catch {set_db $i .preserve true}]} { incr skipped ; continue }
        catch {set_db $i .dont_retime true}
        incr kept
    }
    puts "  $label : $kept instance(s) preserved, $skipped not preservable (hierarchical/unmappable)"
}

puts "  genus_compat: [gx_mode]"

# =============================================================================
#  gx_write_sdc -- forward-annotate the constraints, under MMMC.
#
#      gx_write_sdc asic/syn/out/cwss_m2_asic_top_syn
#
#  THE BUG THIS REPLACES.  run_genus.tcl called plain
#        write_sdc > asic/syn/out/cwss_m2_asic_top_syn.sdc
#  and Genus refused:
#        Error : The 'write_sdc' command requires the '-view' option. [SDC-20]
#              : The design 'design:cwss_m2_asic_top' is in multi-mode timing
#                and requires '-view' ...
#  It refused AFTER opening the file for the redirect, so what you were left
#  with was a zero-byte .sdc that looked like a written file.  The moment a
#  design has more than one analysis view -- which is the moment you set up
#  MMMC, i.e. the moment you started doing this properly -- there is no single
#  "the" SDC, because AV_slow and AV_fast can carry different derates,
#  latencies and uncertainties.  Genus is right to insist.
#
#  So: write ONE SDC PER VIEW, named after the view, and then copy the SETUP
#  view's file to the plain ${base}.sdc name that the rest of the flow and the
#  thesis text refer to.  The copy is a convenience, and the log says which
#  view it came from so nobody has to guess later.
#
#  (Note that write_design -innovus already emits its own per-mode SDC --
#  ${DESIGN}.CM_func.sdc plus the two latency files -- and THAT is what
#  Innovus actually reads.  These files are for you, for the appendix, and for
#  anything driven from the .v + .sdc pair by hand.)
# =============================================================================
proc gx_write_sdc {base} {
    set views {}
    catch {
        foreach v [get_db analysis_views] {
            set n $v
            catch { set n [get_db $v .name] }
            regsub {^analysis_view:} $n "" n
            if {$n ne ""} { lappend views $n }
        }
    }

    set written {}
    foreach v $views {
        set f "${base}_${v}.sdc"
        set ok 0
        set last "not attempted"
        foreach form [list "write_sdc -view $v > $f" "write_sdc -view $v -output $f"] {
            if {![catch {uplevel #0 $form} m]} { set ok 1 ; break }
            set last $m
        }
        if {$ok} {
            lappend written $v $f
            puts "  sdc      : $f"
        } else {
            puts "  *** write_sdc -view $v failed: $last"
            catch { file delete -force $f }
        }
    }

    if {[llength $written]} {
        #  Prefer the SETUP view for the canonical name.  Setup is what the
        #  Fmax claim rests on, so if only one of these files is ever read it
        #  should be that one.  Matched by name rather than by an attribute
        #  whose spelling moves between releases.
        set pick [lindex $written 1] ; set pickv [lindex $written 0]
        foreach {v f} $written {
            if {[string match -nocase *slow* $v] || [string match -nocase *setup* $v]} {
                set pick $f ; set pickv $v ; break
            }
        }
        file copy -force $pick "${base}.sdc"
        puts "  sdc      : ${base}.sdc   <- copy of the $pickv (setup) view"
        return 1
    }

    #  Single-mode design: no -view, and no error either.  Redirect form only --
    #  write_sdc prints to stdout and returns nothing, so capturing its return
    #  value and writing that to a file produces exactly the zero-byte .sdc
    #  this proc exists to stop you from shipping.
    if {![catch {uplevel #0 "write_sdc > ${base}.sdc"} m]} {
        puts "  sdc      : ${base}.sdc   (single analysis view)"
        return 1
    }
    puts "  *** write_sdc produced nothing: $m"
    catch { file delete -force "${base}.sdc" }
    return 0
}
