#!/usr/bin/env python3
"""Regenerate asic/rtl/von_mises_rom.v from rtl/von_mises_thresh.hex.
   Run from the repo root:  python asic/scripts/gen_von_mises_rom.py
"""
import sys, os
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
src  = os.path.join(ROOT, "rtl", "von_mises_thresh.hex")
dst  = os.path.join(ROOT, "asic", "rtl", "von_mises_rom.v")
vals = [int(l.strip(), 16) for l in open(src)
        if l.strip() and not l.strip().startswith("//")]
if len(vals) != 1024:
    sys.exit("expected 1024 entries, found %d" % len(vals))
old = open(dst).read()
head, _ = old.split("        case (addr)\n", 1)
body = "\n".join("            10'd%-4d: threshold_out <= 16'h%04x;" % (i, v)
                  for i, v in enumerate(vals))
tail = ("            default:  threshold_out <= 16'h0000;\n"
        "        endcase\n        end\n    end\nendmodule\n")
open(dst, "w").write(head + "        case (addr)\n" + body + "\n" + tail)
print("regenerated", dst, "with", len(vals), "entries")
