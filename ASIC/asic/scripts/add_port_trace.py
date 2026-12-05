#!/usr/bin/env python3
"""
add_port_trace.py -- add a PORT-ONLY trace block to asic/sim/tb_cwss_asic.v.

    python3 asic/scripts/add_port_trace.py            # add it
    python3 asic/scripts/add_port_trace.py --remove   # take it back out

Idempotent: running it twice does nothing the second time.  The original is
kept as asic/sim/tb_cwss_asic.v.pretrace before the first edit.

WHY A SCRIPT AND NOT A REPLACEMENT FILE.  tb_cwss_asic.v is the one file
that must be byte-identical across all three runs -- that is the entire
argument for having one testbench instead of three.  Shipping a whole new
copy risks silently reverting something; an insertion cannot.
"""
import os, re, sys, shutil

TB   = "asic/sim/tb_cwss_asic.v"
MARK = "PORTTRACE -- port-only trace"

BLOCK = r'''
`ifdef PORTTRACE
    // =========================================================================
    //  PORTTRACE -- port-only trace.   xrun ... +define+PORTTRACE
    //
    //  WHY THIS AND NOT THE PROBE BLOCK ABOVE.  Every signal named here is a
    //  PIN of cwss_m2_asic_top.  Nothing reaches into dut.u_core, so this
    //  block elaborates unchanged against the RTL and against the netlist --
    //  which is the whole point.  The PROBE block cannot exist in a gate run:
    //  u_core is ungrouped and Xcelium refuses at elaborate time with
    //      *E,CUVHNF: Hierarchical name component lookup failed at 'dut.u_core'
    //
    //  Cycle 0 is the first rising edge on which arst_n is high, so the RTL
    //  run and the gate run share an origin and their traces line up.  A line
    //  is written only when one of the traced pins changes, so the files stay
    //  small and
    //
    //      python3 asic/scripts/diff_trace.py \
    //              asic/sim/porttrace_rtl.txt asic/sim/porttrace_gate.txt
    //
    //  reports the FIRST cycle on which the netlist stops agreeing with the
    //  RTL, and which pin moved.  That cycle is the bug's address.  Everything
    //  before it is proven identical; everything after it is consequence.
    // =========================================================================
    integer trc_fh;
    integer trc_cyc;
    reg     trc_first;

    reg        t_init, t_fe1, t_fe2, t_cv, t_pu, t_fd, t_es, t_ag;
    reg [3:0]  t_pa1, t_pa2;

    initial begin
`ifdef SIM_GATE
        trc_fh = $fopen("asic/sim/porttrace_gate.txt", "w");
`else
        trc_fh = $fopen("asic/sim/porttrace_rtl.txt", "w");
`endif
        if (trc_fh == 0) begin
            $display("");
            $display("  FATAL: PORTTRACE could not open its output file.");
            $display("  xrun must be started from the REPO ROOT, the directory");
            $display("  that holds cwss_data_node1.hex and asic/sim/.");
            $display("");
            $finish;
        end
        trc_cyc   = 0;
        trc_first = 1'b1;
        t_init = 1'bx; t_fe1 = 1'bx; t_fe2 = 1'bx; t_cv = 1'bx;
        t_pu   = 1'bx; t_fd  = 1'bx; t_es  = 1'bx; t_ag = 1'bx;
        t_pa1  = 4'bx; t_pa2 = 4'bx;
    end

    always @(posedge clk) if (arst_n) begin
        if (trc_first
            || (init_done       !== t_init)
            || (front_en_1      !== t_fe1)
            || (front_en_2      !== t_fe2)
            || (p_active_1      !== t_pa1)
            || (p_active_2      !== t_pa2)
            || (coop_valid      !== t_cv)
            || (coop_pu_present !== t_pu)
            || (fusion_done     !== t_fd)
            || (coop_early_stop !== t_es)
            || (coop_agree      !== t_ag)) begin
            $fdisplay(trc_fh,
                "c=%0d init=%b fe=%b%b pa=%0d/%0d cv=%b ag=%b pu=%b fd=%b es=%b wb=%0d phi=%0d psd=%0d",
                trc_cyc, init_done, front_en_1, front_en_2,
                p_active_1, p_active_2, coop_valid, coop_agree,
                coop_pu_present, fusion_done, coop_early_stop,
                coop_wb, coop_freq, coop_psd);
            $fflush(trc_fh);
        end
        trc_first <= 1'b0;
        t_init    <= init_done;        t_fe1 <= front_en_1;
        t_fe2     <= front_en_2;       t_pa1 <= p_active_1;
        t_pa2     <= p_active_2;       t_cv  <= coop_valid;
        t_ag      <= coop_agree;       t_pu  <= coop_pu_present;
        t_fd      <= fusion_done;      t_es  <= coop_early_stop;
        trc_cyc   <= trc_cyc + 1;
    end
`endif
'''

def main():
    remove = "--remove" in sys.argv
    if not os.path.exists(TB):
        print("ERROR: %s not found -- run this from the REPO ROOT." % TB)
        return 1
    src = open(TB).read()
    has = MARK in src

    if remove:
        if not has:
            print("PORTTRACE block is not present; nothing to remove.")
            return 0
        src = src.replace(BLOCK, "")
        open(TB, "w").write(src)
        print("removed the PORTTRACE block from %s" % TB)
        return 0

    if has:
        print("PORTTRACE block already present in %s -- nothing to do." % TB)
        return 0

    # last endmodule in the file
    m = None
    for m in re.finditer(r"^\s*endmodule\s*$", src, re.M):
        pass
    if m is None:
        print("ERROR: no endmodule found in %s -- refusing to guess." % TB)
        return 1

    bak = TB + ".pretrace"
    if not os.path.exists(bak):
        shutil.copy2(TB, bak)
        print("backup: %s" % bak)

    src = src[:m.start()] + BLOCK + src[m.start():]
    open(TB, "w").write(src)
    print("inserted the PORTTRACE block into %s (before the final endmodule)" % TB)
    print("nothing changes unless you compile with +define+PORTTRACE")
    return 0

if __name__ == "__main__":
    sys.exit(main())
