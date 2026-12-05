#!/usr/bin/env python3
"""
patch_innovus_tcl.py -- route every set_db in run_innovus.tcl through the
                        compatibility layer, so one wrong attribute name can
                        never again end a place-and-route run.

    python3 asic/scripts/patch_innovus_tcl.py            # patch
    python3 asic/scripts/patch_innovus_tcl.py --revert   # undo

Idempotent.  The original is kept as asic/pnr/run_innovus.tcl.precompat
before the first edit, and --revert restores it byte for byte.

WHAT IT CHANGES
  set_db max_cpus_per_server 6   ->  iv_cpus 6
  set_db <anything else> <val>   ->  iv_set <anything else> <val>
  + source asic/pnr/innovus_compat.tcl and iv_ui_check before the first one
  + iv_summary before the final exit

Trailing  ;# comments and indentation are preserved.  Lines that merely
MENTION set_db inside a # comment are left alone -- only lines whose first
word is set_db are rewritten.
"""
import os, re, shutil, sys

TCL    = "asic/pnr/run_innovus.tcl"
COMPAT = "asic/pnr/innovus_compat.tcl"
BAK    = TCL + ".precompat"
MARK   = "source asic/pnr/innovus_compat.tcl"

HEAD = """#  --- compatibility layer, added by asic/scripts/patch_innovus_tcl.py -------
#  run_innovus.tcl used to die here on `set_db max_cpus_per_server`, which is
#  a GENUS attribute.  Every set_db below now goes through iv_set, which falls
#  back to the legacy command and, failing that, warns loudly and carries on.
source asic/pnr/innovus_compat.tcl
iv_ui_check
#  --------------------------------------------------------------------------
"""

SETDB = re.compile(r"^(?P<ind>\s*)set_db\s+(?P<rest>\S.*?)(?P<cmt>\s*;#.*)?$")


def revert():
    if not os.path.exists(BAK):
        print("no backup at %s -- nothing to revert." % BAK)
        return 1
    shutil.copy2(BAK, TCL)
    print("restored %s from %s" % (TCL, BAK))
    return 0


def main():
    if "--revert" in sys.argv:
        return revert()
    for f in (TCL, COMPAT):
        if not os.path.exists(f):
            print("ERROR: %s not found -- run this from the REPO ROOT." % f)
            return 1

    lines = open(TCL).read().split("\n")
    if any(MARK in l for l in lines):
        print("%s is already patched -- nothing to do." % TCL)
        return 0

    if not os.path.exists(BAK):
        shutil.copy2(TCL, BAK)
        print("backup: %s" % BAK)

    out, changed, first = [], [], True
    for ln in lines:
        m = SETDB.match(ln)
        if m is None:
            out.append(ln)
            continue
        if first:
            out.extend(HEAD.rstrip("\n").split("\n"))
            first = False
        ind  = m.group("ind")
        rest = m.group("rest").rstrip()
        cmt  = m.group("cmt") or ""
        parts = rest.split(None, 1)
        attr  = parts[0]
        val   = parts[1] if len(parts) > 1 else ""
        if attr == "max_cpus_per_server":
            new = "%siv_cpus %s%s" % (ind, val, cmt)
        else:
            new = "%siv_set %s %s%s" % (ind, attr, val, cmt)
        out.append(new.rstrip())
        changed.append((ln.strip(), new.strip()))

    if first:
        print("ERROR: no set_db line found in %s -- refusing to guess." % TCL)
        return 1

    # iv_summary before the final bare exit, else at the end
    idx = None
    for i in range(len(out) - 1, -1, -1):
        if out[i].strip() == "exit":
            idx = i
            break
    summary = ["", "#  what this Innovus release would not accept, if anything",
               "iv_summary", ""]
    if idx is None:
        out.extend(summary)
    else:
        out[idx:idx] = summary

    open(TCL, "w").write("\n".join(out))

    print("patched %s -- %d set_db line(s) rewritten:" % (TCL, len(changed)))
    for a, b in changed:
        print("    %-52s ->  %s" % (a[:52], b))
    print("")
    print("iv_summary inserted %s" % ("before the final exit" if idx is not None
                                      else "at the end of the file"))
    print("revert with:  python3 asic/scripts/patch_innovus_tcl.py --revert")
    return 0


if __name__ == "__main__":
    sys.exit(main())
