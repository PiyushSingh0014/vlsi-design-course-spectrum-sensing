#!/bin/sh
# ===========================================================================
#  Which of the 34 original files is rtl/ missing?
#
#      cd ~/524EC0014
#      sh asic/scripts/check_rtl_complete.sh
#
#  The ASIC flow does not need all 34 -- five are shadowed by asic/ and
#  adc_replay.v is testbench-only.  But your FPGA flow reads every one of
#  them, and that is the build proven on hardware.  Losing one is quiet
#  until the day you go back to Vivado.
# ===========================================================================
LIST=asic/scripts/rtl_expected_34.txt
[ -f "$LIST" ] || { echo "ERROR: $LIST not found"; exit 1; }
[ -d rtl ]     || { echo "ERROR: run from the repo root"; exit 1; }

miss=0
echo
echo "  checking rtl/ against the 34 originals"
echo "  ----------------------------------------"
while read -r f; do
    [ -z "$f" ] && continue
    if [ ! -f "rtl/$f" ]; then
        echo "  MISSING   rtl/$f"
        miss=$((miss+1))
    fi
done < "$LIST"

extra=0
for f in rtl/*.v; do
    b=$(basename "$f")
    grep -qx "$b" "$LIST" || { echo "  EXTRA     rtl/$b   (not one of the 34 -- an ASIC file copied in?)"; extra=$((extra+1)); }
done

echo "  ----------------------------------------"
echo "  present: $(ls rtl/*.v 2>/dev/null | wc -l) of 34    missing: $miss    extra: $extra"
[ "$miss" = "0" ] && [ "$extra" = "0" ] && echo "  rtl/ is complete and clean."
echo
