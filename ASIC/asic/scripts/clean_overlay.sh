#!/bin/sh
# ===========================================================================
#  clean_overlay.sh -- remove the DUPLICATE copies of the design from
#                      asic/rtl/, safely.
#
#      cd ~/524EC0014
#      sh asic/scripts/clean_overlay.sh            # dry run, shows the plan
#      sh asic/scripts/clean_overlay.sh --do       # actually move them
#
#  IT DOES NOT DELETE ANYTHING.  Files are MOVED to asic/_duplicates/ so you
#  can put them back with a single mv if you want to.
#
#  AND IT ONLY MOVES A FILE IF rtl/ ALREADY HAS A BYTE-IDENTICAL COPY.
#  If a file in asic/rtl/ differs from the one in rtl/, it is LEFT ALONE and
#  reported -- because then it is not a duplicate, it is an edit, and only you
#  know which version you meant.
#
#  WHY THIS MATTERS.  asic/ is an overlay: it holds the 5 files that are new
#  or changed for the ASIC port.  The 30-odd design files belong in rtl/, and
#  that is where both Genus scripts look:
#         foreach f [lsort [glob rtl/*.v]]
#  A second copy in asic/rtl/ is never compiled today.  It is dangerous only
#  because it is one edited file list away from being compiled INSTEAD of the
#  real one -- and Xcelium does not stop on a duplicate module, it picks one.
# ===========================================================================
set -e
DO=0
[ "$1" = "--do" ] && DO=1

[ -d rtl ]      || { echo "ERROR: no rtl/ here.  Run from the repo root."; exit 1; }
[ -d asic/rtl ] || { echo "ERROR: no asic/rtl/ here."; exit 1; }

# the five files that genuinely belong to the overlay
KEEP="sram_1r1w.v xilinx_simple_dual_port_2_clock_ram.v von_mises_rom.v reset_sync.v cwss_m2_asic_top.v"

BAK=asic/_duplicates
same=0; diffr=0; kept=0; uniq=0

echo
echo "  asic/rtl/  ->  keep 5 overlay files, move duplicates to $BAK/"
echo "  ---------------------------------------------------------------"

for f in asic/rtl/*.v; do
    b=$(basename "$f")

    case " $KEEP " in *" $b "*)
        echo "  KEEP      $b   (ASIC overlay file)"
        kept=$((kept+1)); continue ;;
    esac

    if [ ! -f "rtl/$b" ]; then
        echo "  KEEP      $b   (no copy in rtl/ -- not a duplicate, leaving it)"
        uniq=$((uniq+1)); continue
    fi

    if cmp -s "$f" "rtl/$b"; then
        echo "  move      $b   (identical to rtl/$b)"
        same=$((same+1))
        if [ "$DO" = "1" ]; then mkdir -p "$BAK"; mv "$f" "$BAK/"; fi
    else
        echo "  *** LEFT  $b   DIFFERS from rtl/$b -- decide which you want"
        diffr=$((diffr+1))
    fi
done

echo "  ---------------------------------------------------------------"
echo "  overlay files kept : $kept        (should be 5)"
echo "  duplicates         : $same"
echo "  differ, left alone : $diffr"
echo "  unique to asic/    : $uniq"
echo

if [ "$DO" = "1" ]; then
    echo "  moved to $BAK/ .  Nothing was deleted."
    echo "  Undo with:   mv $BAK/*.v asic/rtl/"
else
    echo "  DRY RUN -- nothing moved.  Re-run with --do to apply."
fi
echo
echo "  Then re-check:   python3 asic/scripts/check_asic_rtl.py"
echo "                   sh asic/sim/run_sim.sh rtl      (must still be 5 of 5)"
