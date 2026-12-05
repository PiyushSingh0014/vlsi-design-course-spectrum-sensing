#!/usr/bin/env python3
"""
patch_add_shim.py -- make asic/pnr/run_innovus.tcl source asic/pnr/pnr_shim.tcl.

    python3 asic/scripts/patch_add_shim.py            # add
    python3 asic/scripts/patch_add_shim.py --revert

The shim defines global_net_connect (and two others) ONLY when the real
command is missing, so this is safe on any release.  Idempotent; backs up to
asic/pnr/run_innovus.tcl.preshim before the first edit.
"""
import os, shutil, sys

TCL  = "asic/pnr/run_innovus.tcl"
SHIM = "asic/pnr/pnr_shim.tcl"
BAK  = TCL + ".preshim"
SRC  = "source asic/pnr/pnr_shim.tcl"

HEAD = ("#  --- added by asic/scripts/patch_add_shim.py ------------------------------\n"
        "#  global_net_connect does not exist in Innovus 21.15; the Common UI name\n"
        "#  is connect_global_net.  pnr_shim.tcl defines the missing name and\n"
        "#  forwards, so no call site has to be rewritten.\n"
        + SRC + "\n"
        "#  --------------------------------------------------------------------------\n")


def main():
    if "--revert" in sys.argv:
        if os.path.exists(BAK):
            shutil.copy2(BAK, TCL)
            print("restored %s" % TCL)
            return 0
        print("no backup at %s" % BAK)
        return 1

    for f in (TCL, SHIM):
        if not os.path.exists(f):
            print("ERROR: %s not found -- run from the REPO ROOT." % f)
            return 1

    src = open(TCL).read()
    if SRC in src:
        print("%s already sources the shim." % TCL)
        return 0

    if not os.path.exists(BAK):
        shutil.copy2(TCL, BAK)
        print("backup: %s" % BAK)

    open(TCL, "w").write(HEAD + src)
    print("patched %s -- it now sources %s first." % (TCL, SHIM))
    print("revert with:  python3 asic/scripts/patch_add_shim.py --revert")
    return 0


if __name__ == "__main__":
    sys.exit(main())
