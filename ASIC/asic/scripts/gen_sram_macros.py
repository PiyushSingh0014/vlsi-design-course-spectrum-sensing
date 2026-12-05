#!/usr/bin/env python3
# -----------------------------------------------------------------------------
#  gen_sram_macros.py -- build .lib / .lef / .v / .gds for the HE-MCWSS
#                        1R1W memories, because GPDK045 has no compiler.
#
#  WHY THIS FILE EXISTS
#  --------------------
#  Cadence GPDK045 (gsclib045) ships standard cells and a tech LEF.  It ships
#  NO memory compiler and NO memory macros.  The design needs 3.49 Mbit in 44
#  instances, and Innovus cannot place, route or sign off a black box that has
#  no physical or timing view.  So the choice is:
#
#     (a) your institution has a real compiler (ARM Artisan, Synopsys, Faraday,
#         TSMC/UMC via an academic agreement) -- USE IT, and delete this file;
#     (b) OpenRAM against FreePDK45 -- different 45 nm process, layer names do
#         not match gsclib045, needs a mapping layer;
#     (c) this script: a MODELLED macro set that is dimensionally and
#         electrically plausible, snapped to the real gsclib045 site grid, so
#         the whole back-end flow runs and produces a real, routed layout.
#
#  WHAT IS REAL AND WHAT IS MODELLED
#  ---------------------------------
#  REAL   : the site grid (CoreSite 0.2 x 1.71), the routing layers and their
#           pitches, the pin/blockage legality rules, the port list, the
#           Liberty syntax, the read/write protocol.
#  MODEL  : bitcell area, periphery area, access time, setup/hold, pin
#           capacitance, leakage and switching energy.  Every one of those is
#           a named constant in MODEL below.  They are calibrated to published
#           45 nm bulk dual-port SRAM figures, not measured from silicon.
#
#  Consequence you MUST write in the report: timing and power that depend on
#  these macros are ESTIMATES.  Standard-cell timing is not -- that comes from
#  the real gsclib045 Liberty.  Say which is which.
#
#  USAGE
#    python3 gen_sram_macros.py --out ../../sram_macros            # generate
#    python3 gen_sram_macros.py --report --period 2.5              # table only
#    python3 gen_sram_macros.py --out ../../sram_macros --min-bits 4096
# -----------------------------------------------------------------------------

import argparse, math, os, struct, sys, datetime

# =============================================================================
#  1.  THE MEMORY LIST
#
#  Straight out of Genus:  source asic/scripts/report_mem_manifest.tcl
#  DEPTH here is the sram_1r1w DEPTH parameter.  The physical macro is built at
#  the next power of two, because the address bus is already that wide (AW =
#  clog2(DEPTH+1)) and a compiler would round up anyway.  The spare word costs
#  nothing and is never addressed.
# =============================================================================
MANIFEST = [
    # depth, width, count, out_reg   (out_reg is sram_1r1w's, not the macro's)
    (8192, 16, 18, 0),
    (8192, 28,  2, 1),
    (4095, 21,  4, 1),
    (2047, 21,  4, 1),
    (1023, 21,  4, 1),
    ( 511, 21,  4, 1),
    ( 255, 21,  4, 1),
    ( 127, 21,  4, 1),
]

# =============================================================================
#  2.  THE MODEL.  Every number that is not from the PDK lives here.
# =============================================================================
MODEL = {
    # ---- physical -----------------------------------------------------------
    # 8T dual-port (1 read + 1 write, independent addresses) bitcell at 45 nm
    # bulk.  A 6T single-port cell is ~0.346 um^2; the 8T two-port cell is
    # ~1.9-2.0x that.  If you switch the architecture to single-port, halve
    # BITCELL_W and this whole chip gets ~1.4 mm^2 smaller.
    "BITCELL_W_UM":      0.980,   # column pitch
    "BITCELL_H_UM":      0.715,   # row pitch   -> 0.70 um^2 per bit
    "DECODER_FIXED_UM":  6.0,     # row decoder + WL drivers, fixed part
    "DECODER_PER_AW_UM": 1.2,     # ... per address bit
    "CTRL_H_UM":        12.0,     # timing/control strip above the array
    "IO_H_FIXED_UM":    10.0,     # sense amps + write drivers + column mux
    "IO_H_PER_MUX_UM":   2.0,     # ... per doubling of the column mux factor
    "GUARD_UM":          4.0,     # seal/guard ring allowance
    "MUX_CHOICES":      [1, 2, 4, 8, 16, 32],

    # ---- timing (nominal 1.0 V / 25 C, before the corner factor) ------------
    # t_access = A + B*log2(rows) + C*log2(cols).  Calibrated so a 128 Kb
    # two-port macro lands near 1.3 ns nominal, which is mid-range for 45 nm.
    "TACC_A":            0.280,
    "TACC_B_ROWS":       0.075,
    "TACC_C_COLS":       0.045,
    "CORNER_SLOW":       1.35,    # 0.9 V / 125 C  vs nominal
    "CORNER_FAST":       0.62,    # 1.1 V /   0 C  vs nominal
    "SETUP_NS_SLOW":     0.150,   # address/data/enable setup to CLK rise
    "HOLD_NS_SLOW":      0.080,
    "SETUP_NS_FAST":     0.090,
    "HOLD_NS_FAST":      0.050,
    "OUT_TRANS_NS":      0.120,   # output slew at the characterised load

    # ---- electrical ---------------------------------------------------------
    "PIN_CAP_PF":        0.012,   # signal input pin
    "CLK_CAP_PF":        0.030,   # clock pin -- this one feeds the CTS budget
    "MAX_TRANS_NS":      0.280,   # match gsclib045's default_max_transition
    "MAX_CAP_PF":        0.150,
    "LEAK_PW_PER_BIT":   1500.0,  # pW/bit at 0.9 V / 125 C  (= 1.5 nW/bit)
    "LEAK_FAST_MULT":    3.2,     # leakage at 1.1 V / 0 C relative to slow
    "READ_ENERGY_PJ_PER_BIT_ROW": 0.0000085,   # x (cols) x (rows^0.5), see below
}

# gsclib045 facts -- these ARE from the PDK, do not "tune" them.
SITE_W  = 0.20     # CoreSite width  (also the Metal1/2/3/4 pitch)
SITE_H  = 1.71     # CoreSite height = standard cell row height
DBU     = 2000     # tech LEF: DATABASE MICRONS 2000
PIN_LAYER_H = "Metal3"   # horizontal
PIN_LAYER_V = "Metal4"   # vertical
OBS_LAYERS  = ["Metal1", "Metal2", "Metal3", "Metal4"]


def clog2(n):
    return max(1, int(math.ceil(math.log(n, 2))))


class Macro:
    """One compiled-SRAM configuration, sized and characterised."""

    def __init__(self, depth_param, width, count, m):
        self.depth_param = depth_param                 # sram_1r1w DEPTH
        self.width       = width
        self.count       = count
        # AW matches sram_1r1w exactly: ceil(log2(DEPTH)).  The manifest
        # confirms it -- DEPTH8192_AW13 and DEPTH4095_AW12.  The physical
        # macro is built at 1<<AW, so a 4095-word delay line gets a 4096-word
        # macro and the spare word is simply never addressed.
        self.aw          = clog2(depth_param)
        self.depth       = 1 << self.aw
        self.bits        = self.depth * self.width          # physical
        self.bits_rtl    = self.depth_param * self.width    # what the RTL declares
        self.name        = "SRAM2P_%dX%d" % (self.depth, self.width)

        # ---- pick the column mux factor that gets closest to square --------
        best = None
        for mux in m["MUX_CHOICES"]:
            if self.depth % mux:
                continue
            rows = self.depth // mux
            cols = self.width * mux
            aw_um = cols * m["BITCELL_W_UM"]
            ah_um = rows * m["BITCELL_H_UM"]
            score = abs(math.log(aw_um / ah_um, 2))
            if best is None or score < best[0]:
                best = (score, mux, rows, cols, aw_um, ah_um)
        _, self.mux, self.rows, self.cols, self.array_w, self.array_h = best

        # ---- periphery ------------------------------------------------------
        dec_w = m["DECODER_FIXED_UM"] + m["DECODER_PER_AW_UM"] * self.aw
        io_h  = m["IO_H_FIXED_UM"] + m["IO_H_PER_MUX_UM"] * math.log(self.mux, 2)
        raw_w = self.array_w + dec_w + m["GUARD_UM"]
        raw_h = self.array_h + m["CTRL_H_UM"] + io_h + m["GUARD_UM"]

        # ---- snap to the real site grid -------------------------------------
        # Width must be a whole number of CoreSite columns and height a whole
        # number of standard-cell rows, or Innovus cannot abut filler beside
        # the macro and the power rails will not line up.
        self.w = math.ceil(raw_w / SITE_W) * SITE_W
        self.h = math.ceil(raw_h / SITE_H) * SITE_H
        self.w = round(self.w, 4)
        self.h = round(self.h, 4)
        self.area = self.w * self.h

        # ---- timing ---------------------------------------------------------
        t_nom = (m["TACC_A"]
                 + m["TACC_B_ROWS"] * math.log(self.rows, 2)
                 + m["TACC_C_COLS"] * math.log(self.cols, 2))
        self.t_acc_slow = t_nom * m["CORNER_SLOW"]
        self.t_acc_fast = t_nom * m["CORNER_FAST"]

        # ---- power ----------------------------------------------------------
        self.leak_pw_slow = m["LEAK_PW_PER_BIT"] * self.bits
        self.leak_pw_fast = self.leak_pw_slow * m["LEAK_FAST_MULT"]
        self.read_pj = (m["READ_ENERGY_PJ_PER_BIT_ROW"]
                        * self.cols * math.sqrt(self.rows))


# =============================================================================
#  3.  LEF
#
#  Rules being obeyed, all from gsclib045_tech.lef:
#    * CoreSite is 0.2 x 1.71, so a macro that is not a whole number of site
#      columns wide and rows tall cannot have filler abutted beside it and its
#      power rails will not line up with the standard cell rows.
#    * Metal1/3 are HORIZONTAL, Metal2/4 VERTICAL, all pitch 0.2.
#    * Signal pins go on Metal3 on the left edge so the router approaches
#      horizontally on its natural direction.
#    * OBS blocks Metal1 and Metal2 completely (the macro uses them inside) and
#      Metal3 over the array only, leaving a 2 um perimeter where the pins and
#      power rails live.  Metal4 and above are left free -- a real compiled
#      macro would usually block M3 as well, so routing over these macros is
#      slightly OPTIMISTIC.  Say so in the report.
# =============================================================================
PERIM = 2.0          # free perimeter on Metal3
PIN_X0, PIN_X1 = 0.0, 1.6
PIN_TH = 0.10        # pin rect thickness


def pin_list(mc):
    """(name, direction, msb) in the order they are laid out on the edge."""
    p = [("CLK", "INPUT", None), ("WE", "INPUT", None), ("RE", "INPUT", None)]
    p.append(("WADDR", "INPUT",  mc.aw - 1))
    p.append(("WDATA", "INPUT",  mc.width - 1))
    p.append(("RADDR", "INPUT",  mc.aw - 1))
    p.append(("RDATA", "OUTPUT", mc.width - 1))
    return p


def flat_pins(mc):
    out = []
    for nm, d, msb in pin_list(mc):
        if msb is None:
            out.append((nm, d))
        else:
            for b in range(msb + 1):
                out.append(("%s[%d]" % (nm, b), d))
    return out


def pin_y_positions(mc, n):
    """Spread n pins over the usable height, snapped to the 0.2 routing grid."""
    y_lo, y_hi = PERIM + 1.0, mc.h - PERIM - 1.0
    span = y_hi - y_lo
    pitch = span / max(1, n - 1) if n > 1 else 0.0
    pitch = max(0.4, math.floor(pitch / 0.2) * 0.2)     # >= 2 tracks apart
    ys = [round(y_lo + i * pitch, 4) for i in range(n)]
    if ys[-1] > y_hi:                                    # fall back to minimum
        pitch = 0.4
        ys = [round(y_lo + i * pitch, 4) for i in range(n)]
    return ys


def lef_macro(mc):
    L = []
    a = L.append
    a("MACRO %s" % mc.name)
    a("  CLASS BLOCK ;")
    a("  ORIGIN 0 0 ;")
    a("  FOREIGN %s 0 0 ;" % mc.name)
    a("  SIZE %.4f BY %.4f ;" % (mc.w, mc.h))
    a("  SYMMETRY X Y ;")
    fp = flat_pins(mc)
    ys = pin_y_positions(mc, len(fp))
    for (nm, d), y in zip(fp, ys):
        a("  PIN %s" % nm)
        a("    DIRECTION %s ;" % d)
        a("    USE SIGNAL ;")
        a("    PORT")
        a("      LAYER %s ;" % PIN_LAYER_H)
        a("        RECT %.4f %.4f %.4f %.4f ;" % (PIN_X0, y, PIN_X1, y + PIN_TH))
        a("    END")
        a("  END %s" % nm)
    # ---- power: full-width Metal3 rails inside the free perimeter ----------
    for nm, use, y0 in (("VDD", "POWER", mc.h - 1.4), ("VSS", "GROUND", 0.6)):
        a("  PIN %s" % nm)
        a("    DIRECTION INOUT ;")
        a("    USE %s ;" % use)
        a("    SHAPE ABUTMENT ;")
        a("    PORT")
        a("      LAYER %s ;" % PIN_LAYER_H)
        a("        RECT 0.0000 %.4f %.4f %.4f ;" % (y0, mc.w, y0 + 0.8))
        a("    END")
        a("  END %s" % nm)
    # ---- blockages ----------------------------------------------------------
    a("  OBS")
    a("    LAYER Metal1 ;")
    a("      RECT 0.0000 0.0000 %.4f %.4f ;" % (mc.w, mc.h))
    a("    LAYER Metal2 ;")
    a("      RECT 0.0000 0.0000 %.4f %.4f ;" % (mc.w, mc.h))
    a("    LAYER Metal3 ;")
    a("      RECT %.4f %.4f %.4f %.4f ;" % (PERIM, PERIM, mc.w - PERIM, mc.h - PERIM))
    a("  END")
    a("END %s" % mc.name)
    return "\n".join(L)


def write_lef(macros, path, stamp):
    with open(path, "w") as f:
        f.write("# %s\n" % os.path.basename(path))
        f.write("# Generated by gen_sram_macros.py on %s\n" % stamp)
        f.write("# MODELLED macros -- see sram_macros/README.md before you quote\n")
        f.write("# any number that comes out of them.\n")
        f.write("VERSION 5.7 ;\n")
        f.write("BUSBITCHARS \"[]\" ;\n")
        f.write("DIVIDERCHAR \"/\" ;\n\n")
        for mc in macros:
            f.write(lef_macro(mc))
            f.write("\n\n")
        f.write("END LIBRARY\n")


# =============================================================================
#  4.  LIBERTY
#
#  Units, threshold percentages and table index grids are copied from
#  gsclib045 so the two libraries interpolate on the same axes and no tool has
#  to rescale anything.  The VALUES in the tables are from MODEL above.
# =============================================================================
TRANS_IDX = "0.008, 0.100, 0.280"
CAP_IDX   = "0.005, 0.050, 0.150"

PG_REFS = ("      related_power_pin : VDD;",
           "      related_ground_pin : VSS;")

CAP_SLOPE_NS_PER_PF   = 2.50   # output driver: extra delay per pF of load
TRANS_SLOPE           = 0.15   # delay sensitivity to input slew
OUT_TRANS_BASE_NS     = 0.060
OUT_TRANS_PER_PF      = 3.00


def _table(name, template, rows):
    out = ["        %s (%s) {" % (name, template),
           '          index_1 ("%s");' % TRANS_IDX,
           '          index_2 ("%s");' % CAP_IDX,
           "          values ("]
    out.append(", \\\n".join('            "%s"' % r for r in rows))
    out.append("          );")
    out.append("        }")
    return "\n".join(out)


def _delay_tables(base_ns):
    rows = []
    for t in (0.008, 0.100, 0.280):
        vals = []
        for c in (0.005, 0.050, 0.150):
            vals.append("%.4f" % (base_ns + CAP_SLOPE_NS_PER_PF * c + TRANS_SLOPE * t))
        rows.append(", ".join(vals))
    trows = []
    for t in (0.008, 0.100, 0.280):
        vals = []
        for c in (0.005, 0.050, 0.150):
            vals.append("%.4f" % (OUT_TRANS_BASE_NS + OUT_TRANS_PER_PF * c))
        trows.append(", ".join(vals))
    return rows, trows


def _constraint_table(name, value):
    out = ["        %s (mem_constraint_template) {" % name,
           '          index_1 ("%s");' % TRANS_IDX,
           '          index_2 ("%s");' % TRANS_IDX,
           "          values ("]
    rows = [", ".join("%.4f" % value for _ in range(3)) for _ in range(3)]
    out.append(", \\\n".join('            "%s"' % r for r in rows))
    out.append("          );")
    out.append("        }")
    return "\n".join(out)


def lib_header(libname, opcond, volt, temp, stamp):
    return """/* %s -- MODELLED two-port SRAM macros for HE-MCWSS on GPDK045.
   Generated by asic/scripts/gen_sram_macros.py on %s.

   THESE ARE NOT COMPILER-CHARACTERISED MODELS.  Area, access time, setup,
   hold, pin capacitance, leakage and switching energy all come from the
   MODEL dictionary in that script, calibrated to published 45 nm bulk
   dual-port SRAM figures.  The standard-cell timing this library is used
   alongside IS real (gsclib045).  Keep the distinction in the report.       */
library (%s) {
  delay_model : table_lookup;
  capacitive_load_unit (1, pf);
  current_unit : "1mA";
  leakage_power_unit : "1pW";
  pulling_resistance_unit : "1kohm";
  time_unit : "1ns";
  voltage_unit : "1V";
  voltage_map (VDD, %.2f);
  voltage_map (VSS, 0);
  nom_process : 1;
  nom_temperature : %g;
  nom_voltage : %.2f;
  default_fanout_load : 1;
  default_max_transition : %.3f;
  input_threshold_pct_rise : 50;
  input_threshold_pct_fall : 50;
  output_threshold_pct_rise : 50;
  output_threshold_pct_fall : 50;
  slew_lower_threshold_pct_rise : 30;
  slew_upper_threshold_pct_rise : 70;
  slew_lower_threshold_pct_fall : 30;
  slew_upper_threshold_pct_fall : 70;
  slew_derate_from_library : 0.5;
  operating_conditions (%s) {
    process : 1;
    temperature : %g;
    voltage : %.2f;
  }
  default_operating_conditions : %s;

  lu_table_template (mem_delay_template) {
    variable_1 : input_net_transition;
    variable_2 : total_output_net_capacitance;
    index_1 ("%s");
    index_2 ("%s");
  }
  lu_table_template (mem_constraint_template) {
    variable_1 : constrained_pin_transition;
    variable_2 : related_pin_transition;
    index_1 ("%s");
    index_2 ("%s");
  }
  power_lut_template (mem_energy_template) {
    variable_1 : input_transition_time;
    index_1 ("%s");
  }
""" % (libname, stamp, libname, volt, temp, volt, MODEL["MAX_TRANS_NS"],
       opcond, temp, volt, opcond,
       TRANS_IDX, CAP_IDX, TRANS_IDX, TRANS_IDX, TRANS_IDX)


def lib_bus_types(macros):
    widths = sorted({mc.aw for mc in macros} | {mc.width for mc in macros})
    out = []
    for w in widths:
        out.append("""  type (bus%d) {
    base_type : array;
    data_type : bit;
    bit_width : %d;
    bit_from : %d;
    bit_to : 0;
    downto : true;
  }""" % (w, w, w - 1))
    return "\n".join(out)


def lib_cell(mc, slow, stamp):
    t_acc  = mc.t_acc_slow if slow else mc.t_acc_fast
    setup  = MODEL["SETUP_NS_SLOW"] if slow else MODEL["SETUP_NS_FAST"]
    hold   = MODEL["HOLD_NS_SLOW"]  if slow else MODEL["HOLD_NS_FAST"]
    leak   = mc.leak_pw_slow if slow else mc.leak_pw_fast
    drows, trows = _delay_tables(t_acc)

    L = []
    a = L.append
    a("  cell (%s) {" % mc.name)
    a("    area : %.3f;" % mc.area)
    a("    dont_use : true;")
    a("    dont_touch : true;")
    a("    is_macro_cell : true;")
    a("    interface_timing : true;")
    a("    cell_leakage_power : %.1f;" % leak)
    a("    memory () {")
    a("      type : ram;")
    a("      address_width : %d;" % mc.aw)
    a("      word_width : %d;" % mc.width)
    a("    }")
    a('    pg_pin (VDD) { voltage_name : "VDD"; pg_type : primary_power; }')
    a('    pg_pin (VSS) { voltage_name : "VSS"; pg_type : primary_ground; }')
    #  gsclib045 carries BOTH cell_leakage_power and a leakage_power() group
    #  keyed to the power pin, and every pin names its power and ground pins.
    #  A library that declares pg_pin but omits those references is legal
    #  Liberty and still makes Innovus's power engine complain, so match the
    #  library this one has to sit beside.
    a("    leakage_power () {")
    a("      value : %.1f;" % leak)
    a("      related_pg_pin : VDD;")
    a("    }")

    # ---- clock --------------------------------------------------------------
    a("    pin (CLK) {")
    a('      direction : "input";')
    a(PG_REFS[0]) ; a(PG_REFS[1])
    a("      clock : true;")
    a("      capacitance : %.4f;" % MODEL["CLK_CAP_PF"])
    a("      max_transition : %.3f;" % MODEL["MAX_TRANS_NS"])
    a("      min_pulse_width_high : %.4f;" % (0.35 * t_acc))
    a("      min_pulse_width_low  : %.4f;" % (0.35 * t_acc))
    a("      min_period : %.4f;" % (t_acc + setup + 0.05))
    a("      internal_power () {")
    a("        related_pg_pin : VDD;")
    a("        rise_power (mem_energy_template) {")
    a('          index_1 ("%s");' % TRANS_IDX)
    a('          values ("%.6f, %.6f, %.6f");' % (mc.read_pj, mc.read_pj, mc.read_pj))
    a("        }")
    a("        fall_power (mem_energy_template) {")
    a('          index_1 ("%s");' % TRANS_IDX)
    a('          values ("%.6f, %.6f, %.6f");' % (0.15 * mc.read_pj,
                                                  0.15 * mc.read_pj,
                                                  0.15 * mc.read_pj))
    a("        }")
    a("      }")
    a("    }")

    # ---- scalar control inputs ---------------------------------------------
    for nm in ("WE", "RE"):
        a("    pin (%s) {" % nm)
        a('      direction : "input";')
        a(PG_REFS[0]) ; a(PG_REFS[1])
        a("      capacitance : %.4f;" % MODEL["PIN_CAP_PF"])
        a("      max_transition : %.3f;" % MODEL["MAX_TRANS_NS"])
        a("      timing () {")
        a('        related_pin : "CLK";')
        a("        timing_type : setup_rising;")
        a(_constraint_table("rise_constraint", setup))
        a(_constraint_table("fall_constraint", setup))
        a("      }")
        a("      timing () {")
        a('        related_pin : "CLK";')
        a("        timing_type : hold_rising;")
        a(_constraint_table("rise_constraint", hold))
        a(_constraint_table("fall_constraint", hold))
        a("      }")
        a("    }")

    # ---- input buses --------------------------------------------------------
    for nm, w, extra in (("WADDR", mc.aw,    "      memory_write () { address : WADDR; clocked_on : \"CLK\"; }"),
                         ("WDATA", mc.width, None),
                         ("RADDR", mc.aw,    None)):
        a("    bus (%s) {" % nm)
        a("      bus_type : bus%d;" % w)
        a('      direction : "input";')
        a(PG_REFS[0]) ; a(PG_REFS[1])
        a("      capacitance : %.4f;" % MODEL["PIN_CAP_PF"])
        a("      max_transition : %.3f;" % MODEL["MAX_TRANS_NS"])
        if extra:
            a(extra)
        a("      timing () {")
        a('        related_pin : "CLK";')
        a("        timing_type : setup_rising;")
        a(_constraint_table("rise_constraint", setup))
        a(_constraint_table("fall_constraint", setup))
        a("      }")
        a("      timing () {")
        a('        related_pin : "CLK";')
        a("        timing_type : hold_rising;")
        a(_constraint_table("rise_constraint", hold))
        a(_constraint_table("fall_constraint", hold))
        a("      }")
        a("    }")

    # ---- output bus ---------------------------------------------------------
    a("    bus (RDATA) {")
    a("      bus_type : bus%d;" % mc.width)
    a('      direction : "output";')
    a(PG_REFS[0]) ; a(PG_REFS[1])
    a("      max_capacitance : %.4f;" % MODEL["MAX_CAP_PF"])
    a("      memory_read () { address : RADDR; }")
    a("      timing () {")
    a('        related_pin : "CLK";')
    a("        timing_type : rising_edge;")
    a("        timing_sense : non_unate;")
    a(_table("cell_rise",      "mem_delay_template", drows))
    a(_table("rise_transition", "mem_delay_template", trows))
    a(_table("cell_fall",      "mem_delay_template", drows))
    a(_table("fall_transition", "mem_delay_template", trows))
    a("      }")
    a("    }")
    a("  }")
    return "\n".join(L)


def write_lib(macros, path, slow, stamp):
    libname = "sram_macros_slow" if slow else "sram_macros_fast"
    opcond  = "PVT_0P9V_125C" if slow else "PVT_1P1V_0C"
    volt    = 0.9 if slow else 1.1
    temp    = 125.0 if slow else 0.0
    with open(path, "w") as f:
        f.write(lib_header(libname, opcond, volt, temp, stamp))
        f.write(lib_bus_types(macros))
        f.write("\n\n")
        for mc in macros:
            f.write(lib_cell(mc, slow, stamp))
            f.write("\n\n")
        f.write("}\n")


# =============================================================================
#  5.  VERILOG (for gate-level simulation)
#
#  READ-OLD ON COLLISION, matching sram_1r1w's G_BEHAV branch exactly.  That is
#  the semantics the FPGA build was signed off against and the reason
#  vector_accumulator does not double-count.  Do not "improve" it.
# =============================================================================
def verilog_macro(mc):
    return """
// ---------------------------------------------------------------------------
//  %s : %d words x %d bits, 1 write port + 1 read port, one clock.
//  Read latency 1 cycle.  Read-old on a same-address collision.
// ---------------------------------------------------------------------------
module %s (
    input                CLK,
    input                WE,
    input      [%2d:0]    WADDR,
    input      [%2d:0]    WDATA,
    input                RE,
    input      [%2d:0]    RADDR,
    output     [%2d:0]    RDATA
);
    reg [%d:0] mem [0:%d];
    reg [%d:0] q_r;

    always @(posedge CLK) begin
        if (WE) mem[WADDR] <= WDATA;
        if (RE) q_r        <= mem[RADDR];
    end

    assign RDATA = q_r;
endmodule
""" % (mc.name, mc.depth, mc.width, mc.name,
       mc.aw - 1, mc.width - 1, mc.aw - 1, mc.width - 1,
       mc.width - 1, mc.depth - 1, mc.width - 1)


def write_verilog(macros, path, stamp):
    with open(path, "w") as f:
        f.write("`timescale 1 ns/1 ps\n")
        f.write("// Generated by asic/scripts/gen_sram_macros.py on %s\n" % stamp)
        f.write("// Simulation models for the MODELLED SRAM macros.  Behavioural\n")
        f.write("// only -- no timing checks; back-annotate from the SDF instead.\n")
        for mc in macros:
            f.write(verilog_macro(mc))


# =============================================================================
#  6.  GDSII
#
#  A placeholder: the macro outline plus its pin shapes, nothing inside.  Its
#  only job is to let streamout produce a complete, openable GDS instead of
#  dying on a missing cell.  A real macro's interior comes from the compiler
#  and is merged at this same step.  SAY THIS IN THE REPORT -- a GDS whose
#  memories are hollow is honest; one presented as a full layout is not.
# =============================================================================
GDS_DBU_UM = 0.0005                  # 0.5 nm, matching DATABASE MICRONS 2000
LAYER_OUTLINE = (63, 0)              # prBoundary in most gsclib045 layer maps
LAYER_PIN     = (34, 0)              # Metal3 drawing -- check your layer map


def _rec(rtype, dtype, payload=b""):
    return struct.pack(">HBB", len(payload) + 4, rtype, dtype) + payload


def _real8(v):
    if v == 0:
        return b"\x00" * 8
    sign = 0x80 if v < 0 else 0x00
    v = abs(v)
    exp = 0
    while v >= 1.0:
        v /= 16.0
        exp += 1
    while v < 1.0 / 16.0:
        v *= 16.0
        exp -= 1
    mant = int(round(v * (1 << 56)))
    if mant >= (1 << 56):                 # rounding pushed it over
        mant >>= 4
        exp += 1
    return struct.pack(">B", sign | (exp + 64)) + mant.to_bytes(7, "big")


def _ascii(s):
    b = s.encode("ascii")
    if len(b) % 2:
        b += b"\x00"
    return b


def _boundary(layer, dt, x0, y0, x1, y1):
    pts = [(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)]
    xy = b"".join(struct.pack(">ii", int(round(x / GDS_DBU_UM)),
                                    int(round(y / GDS_DBU_UM))) for x, y in pts)
    return (_rec(0x08, 0x00)
            + _rec(0x0D, 0x02, struct.pack(">h", layer))
            + _rec(0x0E, 0x02, struct.pack(">h", dt))
            + _rec(0x10, 0x03, xy)
            + _rec(0x11, 0x00))


def write_gds(macros, path, stamp):
    now = datetime.datetime.now()
    ts = struct.pack(">6h", now.year, now.month, now.day,
                     now.hour, now.minute, now.second) * 2
    out = [_rec(0x00, 0x02, struct.pack(">h", 600)),
           _rec(0x01, 0x02, ts),
           _rec(0x02, 0x06, _ascii("SRAM_MACROS")),
           _rec(0x03, 0x05, _real8(GDS_DBU_UM) + _real8(GDS_DBU_UM * 1e-6))]
    for mc in macros:
        out.append(_rec(0x05, 0x02, ts))
        out.append(_rec(0x06, 0x06, _ascii(mc.name)))
        out.append(_boundary(LAYER_OUTLINE[0], LAYER_OUTLINE[1],
                             0.0, 0.0, mc.w, mc.h))
        fp = flat_pins(mc)
        for (nm, d), y in zip(fp, pin_y_positions(mc, len(fp))):
            out.append(_boundary(LAYER_PIN[0], LAYER_PIN[1],
                                 PIN_X0, y, PIN_X1, y + PIN_TH))
        out.append(_rec(0x07, 0x00))
    out.append(_rec(0x04, 0x00))
    with open(path, "wb") as f:
        f.write(b"".join(out))


# =============================================================================
#  7.  MAIN
# =============================================================================
def build(min_bits):
    macros, skipped = [], []
    for depth, width, count, _oreg in MANIFEST:
        mc = Macro(depth, width, count, MODEL)
        if depth * width >= min_bits:
            macros.append(mc)
        else:
            skipped.append(mc)
    macros.sort(key=lambda m: -m.bits)
    return macros, skipped


FLOP_AREA_UM2 = 6.156     # DFFRHQX1 in slow_vdd1v0: 136447.740 um^2 / 22165


def report(macros, skipped, period, uncert):
    print()
    print("  MODELLED SRAM MACROS -- gen_sram_macros.py")
    print("  " + "-" * 106)
    print("  %-16s %5s %9s %9s %5s %6s %9s %9s %8s %9s" %
          ("macro", "used", "W (um)", "H (um)", "mux", "rows",
           "area um2", "total um2", "tacc ns", "logic ns"))
    print("  " + "-" * 106)
    tot_macro = 0.0
    worst = []
    for mc in macros:
        tot = mc.area * mc.count
        tot_macro += tot
        budget = period - uncert - MODEL["SETUP_NS_SLOW"] - mc.t_acc_slow
        print("  %-16s %5d %9.2f %9.2f %5d %6d %9.0f %9.0f %8.3f %9.3f" %
              (mc.name, mc.count, mc.w, mc.h, mc.mux, mc.rows,
               mc.area, tot, mc.t_acc_slow, budget))
        if budget < 0.25 * period:
            worst.append((mc, budget))
    print("  " + "-" * 106)
    print("  macro silicon %79.0f um2 = %.3f mm2"
          % (tot_macro, tot_macro / 1e6))

    if skipped:
        bits = sum(m.bits_rtl * m.count for m in skipped)
        print()
        print("  below the macro threshold, so these stay flip-flops:")
        for mc in skipped:
            print("      %-16s x%-3d %8d bits -> %9.0f um2 of flops"
                  % (mc.name, mc.count, mc.bits_rtl * mc.count,
                     mc.bits_rtl * mc.count * FLOP_AREA_UM2))
        print("      %-16s     %8d bits    %9.0f um2  = %.3f mm2"
              % ("TOTAL", bits, bits * FLOP_AREA_UM2,
                 bits * FLOP_AREA_UM2 / 1e6))
        alt = sum(m.area * m.count for m in skipped)
        print("      as macros instead they would cost %.0f um2 (%.3f mm2)."
              % (alt, alt / 1e6))
        if alt < bits * FLOP_AREA_UM2:
            print("      -> lowering MIN_MACRO_BITS to %d saves %.3f mm2."
                  % (min(m.bits_rtl for m in skipped),
                     (bits * FLOP_AREA_UM2 - alt) / 1e6))

    if worst:
        print()
        print("  *** ACCESS TIME WARNING ***")
        print("  At a %.2f ns period with %.2f ns post-CTS uncertainty, these"
              % (period, uncert))
        print("  macros leave under a quarter of the cycle for the logic that")
        print("  reads them.  vector_accumulator reads a bin, adds to it and")
        print("  writes it back, so that logic is an adder, not a wire:")
        for mc, budget in worst:
            print("      %-16s tacc %.3f ns -> %.3f ns for downstream logic"
                  % (mc.name, mc.t_acc_slow, budget))
        print("  Fixes, cheapest first: raise the period; set OUT_REG = 1 on")
        print("  these instances so the macro gets two cycles; or bank the")
        print("  array (2 x half-depth + an output mux) to cut tacc.")
    print()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", help="write collateral into this directory")
    ap.add_argument("--report", action="store_true", help="print the table only")
    ap.add_argument("--period", type=float, default=2.5, help="target clock ns")
    ap.add_argument("--uncert", type=float, default=0.05,
                    help="post-CTS clock uncertainty ns")
    ap.add_argument("--min-bits", type=int, default=16384,
                    help="must match MIN_MACRO_BITS in sram_1r1w.v")
    ap.add_argument("--no-gds", action="store_true")
    args = ap.parse_args()

    macros, skipped = build(args.min_bits)
    report(macros, skipped, args.period, args.uncert)
    if args.report or not args.out:
        return 0

    stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    for sub in ("lib", "lef", "verilog", "gds"):
        os.makedirs(os.path.join(args.out, sub), exist_ok=True)
    write_lef(macros, os.path.join(args.out, "lef", "sram_macros.lef"), stamp)
    write_lib(macros, os.path.join(args.out, "lib", "sram_macros_slow.lib"),
              True, stamp)
    write_lib(macros, os.path.join(args.out, "lib", "sram_macros_fast.lib"),
              False, stamp)
    write_verilog(macros, os.path.join(args.out, "verilog", "sram_macros.v"),
                  stamp)
    if not args.no_gds:
        write_gds(macros, os.path.join(args.out, "gds", "sram_macros.gds"),
                  stamp)
    print("  written into %s" % os.path.abspath(args.out))
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
