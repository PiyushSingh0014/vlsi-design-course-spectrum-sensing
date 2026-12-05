# =============================================================================
#  constraints.sdc -- HE-MCWSS M = 2, ASIC
#
#  Read by Genus and carried into Innovus.  Everything derives from
#  asic/setup/lib_setup.tcl so the period lives in exactly one place.
#
#  WHAT THIS DESIGN'S TIMING ACTUALLY LOOKS LIKE.  There is one clock, one
#  asynchronous reset, and no clock domain crossings -- the whole core is
#  synchronous to sys_clk.  That is unusually simple for a chip this size, and
#  it means the SDC's job is almost entirely (a) name the clock, (b) stop the
#  tool wasting effort on paths that are not real, and (c) budget the I/O.
#  Resist the urge to add more.
# =============================================================================

#  >>> THIS IS THE ONE PLACE THE CLOCK PERIOD IS DEFINED. <<<
#  asic/setup/lib_setup.tcl parses this line; Innovus reads this file directly.
#  Change it here and nowhere else.
#
#  2.5 ns (400 MHz) was the target.  The logic-only Genus run closed at
#  -463 ps on it -- i.e. 2963 ps, ~337 MHz -- and that run carried NO wire
#  delay at all (wireload <none>, net area 0.000), so post-route will be worse.
#  3.2 ns is the first period with enough margin to survive extraction.
set CLK_PERIOD 3.2
set CLK_NAME   sys_clk
set CLK_PORT   clk

# ---- the clock ---------------------------------------------------------------
create_clock -name $CLK_NAME -period $CLK_PERIOD [get_ports $CLK_PORT]

#  Pre-CTS there is no clock tree, so the uncertainty has to carry the skew you
#  have not built yet plus jitter.  Innovus drops this to 0.05 after CTS (see
#  run_innovus.tcl) -- if you forget, you sign off 100 ps pessimistic and buy
#  area you did not need.
set_clock_uncertainty 0.15 [get_clocks $CLK_NAME]
set_clock_latency     0.30 [get_clocks $CLK_NAME]
set_clock_transition  0.08 [get_clocks $CLK_NAME]

# ---- reset -------------------------------------------------------------------
#  arst_n is asynchronous BY CONSTRUCTION -- that is what reset_sync is for.
#  Cut it, and let the recovery/removal check happen on the synchroniser's
#  output where it is real.
set_false_path -from [get_ports arst_n]

# ---- quasi-static configuration ----------------------------------------------
#  cfg_sdi/shift/load and sys_en are written once before a sensing period and
#  held for ~124,000 cycles.  Timing them as single-cycle inputs lets the pad
#  path compete with the FFT for the critical path and understates Fmax.
#  On a real deployment these come from a slow control bus.
set_false_path -from [get_ports cfg_sdi]
set_false_path -from [get_ports cfg_shift]
set_false_path -from [get_ports cfg_load]
set_false_path -from [get_ports sys_en]
set_false_path -from [get_ports start]

# ---- the ADC interface : the only real-time input ---------------------------
#  32 bits arriving from an external converter.  Budget 30% of the period for
#  the converter's clock-to-out plus board flight time, which is the same
#  budget the FPGA characterisation used, so the two Fmax numbers stay
#  comparable.  Tighten it when you have a real converter datasheet.
set ADC_IN [get_ports {din_r_1[*] din_i_1[*] din_r_2[*] din_i_2[*]}]
set_input_delay -clock $CLK_NAME -max [expr {0.30 * $CLK_PERIOD}] $ADC_IN
set_input_delay -clock $CLK_NAME -min 0.05                        $ADC_IN

# ---- outputs -----------------------------------------------------------------
#  front_en_1/2 are the ADC sample enables and ARE real-time: they gate a
#  converter, so they get a proper budget.  Everything else is a per-period
#  result read by a host and can have a relaxed one.
set_output_delay -clock $CLK_NAME -max [expr {0.35 * $CLK_PERIOD}] \
    [get_ports {front_en_1 front_en_2}]
set_output_delay -clock $CLK_NAME -min 0.0 \
    [get_ports {front_en_1 front_en_2}]

set RESULT_OUT [get_ports {coop_valid coop_freq[*] coop_wb[*] coop_psd[*] \
                           coop_agree coop_pu_present fusion_done \
                           coop_early_stop p_active_1[*] p_active_2[*] init_done}]
set_output_delay -clock $CLK_NAME -max [expr {0.50 * $CLK_PERIOD}] $RESULT_OUT
set_output_delay -clock $CLK_NAME -min 0.0                         $RESULT_OUT

# ---- drive and load ----------------------------------------------------------
#  Without these the tool assumes an infinitely strong driver and no load, and
#  the I/O timing it reports is fiction.
#  BUFX2 pins are Y (out) and A (in) -- confirmed in gsclib045_macro.lef.
set_driving_cell -lib_cell BUFX2 -pin Y [all_inputs] -no_design_rule
set_input_transition 0.10 [all_inputs]
set_load 0.05 [all_outputs]

# ---- design rules ------------------------------------------------------------
#  Cap transition well inside the library's characterisation range.  A design
#  that meets timing on slow, badly-sloped nets fails when the extractor gets
#  hold of it.
#  The library's own default_max_transition is 0.28 ns; 0.25 keeps every net
#  inside the characterised range with margin.  A design that meets timing on
#  badly-sloped nets stops meeting it the moment a real extractor is involved.
set_max_transition   0.25 [current_design]
set_max_capacitance  0.15 [current_design]
set_max_fanout       32   [current_design]

# ---- clock gating ------------------------------------------------------------
#  Genus inserts TLATNTSCAX* cells from the `if (sys_en)` and `if (front_en)`
#  enables all over this design -- that is Novelty 2, Dynamic Coset Scaling,
#  becoming real gates instead of an FPGA BUFGCE.  gsclib045 declares them
#  clock_gating_integrated_cell : "latch_posedge" with pins CK / E / ECK / SE.
#  The enable must arrive a setup time before the clock falls, hence this.
set_clock_gating_check -setup 0.10 -hold 0.05 [current_design]

# ---- the memory-clear path ---------------------------------------------------
#  init_cnt in cwss_m2_asic_top and clr_cnt inside every sram_1r1w run once at
#  power-up and are architecturally slow.  They are NOT false paths -- they are
#  ordinary synchronous logic and must close -- but they are worth grouping so
#  you can see them separately from the datapath.
group_path -name MEM_CLEAR -to [get_pins -hierarchical *clr_cnt*/D] -weight 0.5
group_path -name ADC_IN    -from $ADC_IN
group_path -name RESULTS   -to   $RESULT_OUT
