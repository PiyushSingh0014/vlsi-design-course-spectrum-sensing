#!/bin/sh
# ===========================================================================
#  Physical verification.  Pegasus is Cadence's signoff DRC/LVS; if your lab
#  has Assura instead the runsets differ but the sequence does not.
#
#      cd <repo root>
#      sh asic/signoff/run_drc_lvs.sh
#
#  WHAT EACH ONE ANSWERS -- they are not interchangeable:
#
#    DRC  "can this be manufactured?"  Spacing, width, density, antenna.
#         Innovus already ran verify_drc, but that checks the ROUTER's rules,
#         which are a simplified subset.  Signoff DRC checks the foundry's.
#         A design can be clean in Innovus and fail signoff DRC; density and
#         antenna are the usual reasons.
#
#    LVS  "is the layout the circuit you designed?"  Extracts a netlist from
#         the GDS and compares it to the schematic netlist.  This is the check
#         that catches a power net that never got connected, a macro whose
#         pins were routed to the wrong nets, and a cell that filler insertion
#         quietly overlapped.
#
#  ANTENNA is worth its own line.  It is not a logic problem and not a timing
#  problem: long metal collects charge during plasma etch and punches through
#  thin gate oxide before the chip is ever powered. Innovus's
#  verify_process_antenna flags it; the fix is diode insertion or layer
#  jumping, and it must be clean before tapeout.
# ===========================================================================
set -e
: ${PDK_HOME:=/opt/cadence/pdk/gpdk045}
DESIGN=cwss_m2_asic_top
OUT=asic/signoff/out
mkdir -p $OUT/drc $OUT/lvs

GDS=$OUT/${DESIGN}.gds
NET=$OUT/${DESIGN}_lvs.v

[ -f "$GDS" ] || { echo "ERROR: $GDS missing -- run Innovus streamout first"; exit 1; }
[ -f "$NET" ] || { echo "ERROR: $NET missing"; exit 1; }

echo "=== DRC ==="
pegasus -drc -dp8 -log $OUT/drc/drc.log \
        -control $PDK_HOME/pegasus/gpdk045_drc.rul \
        -gds "$GDS" -topcell $DESIGN

echo "=== LVS ==="
pegasus -lvs -dp8 -log $OUT/lvs/lvs.log \
        -control $PDK_HOME/pegasus/gpdk045_lvs.rul \
        -gds "$GDS" -topcell $DESIGN \
        -source_netlist "$NET" -source_top $DESIGN

echo
echo "=== SUMMARY ==="
grep -iE "TOTAL RESULTS|ERROR|CLEAN|MATCH|MISMATCH" $OUT/drc/drc.log $OUT/lvs/lvs.log || true
echo
echo "  DRC results : $OUT/drc/"
echo "  LVS results : $OUT/lvs/"
echo
echo "  A clean LVS with a non-clean DRC is normal mid-flow and not done."
echo "  A clean DRC with a non-clean LVS means the layout is not your circuit."
