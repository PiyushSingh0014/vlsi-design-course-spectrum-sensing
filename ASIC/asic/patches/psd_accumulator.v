`timescale 1 ns/ 1 ps
// -----------------------------------------------------------------------------
// HE-MCWSS Step 1 power-spectrum store.
//     Y_k = sum_r  Y_k^(r) * conj(Y_k^(r))          (ACQUIRE phase)
//     Y_k = Y_k / P_active                          (READOUT phase)
//
// FIXES vs. original
//  1. /P_active, NOT /13.  The original did (X * 5041) >> 16, a hard-wired
//     divide by 13.  Under Dynamic Coset Scaling P_active can be any value from
//     R_MIN to P_m, so the PSD was wrong by up to 2.6x exactly when the
//     early-stop novelty fired.  Normalisation now uses recip_rom(P_active).
//  2. Read-out is a proper N_m-clock sweep driven by the FSM instead of a
//     free-running counter that had to be guessed at from outside.
//  3. Port B stays available for the Step 6 random-access lookup
//     X_f(p) = Y_k(p), including peer nodes' frequency vectors.
// -----------------------------------------------------------------------------
// REV 15 -- LU_PIPE : the DSP that took over as the critical path.
//
//   ram_reg (BRAM DOUT) -> lu_scaled (DSP) -> PCOUT -> lu_scaled__0 (DSP)
//                       -> saturate LUTs   -> lu_data_reg
//
// LU_PIPE = 1 puts one register on the product so Vivado can use the DSP's own
// PREG, splitting the cone into  BRAM -> DSP -> PREG  and  PREG -> sat -> FF.
// A PIPELINE change, not an arithmetic one.  Costs one clock of port-B latency,
// absorbed by final_decision_unit's LU_LAT.
// -----------------------------------------------------------------------------
// REV 16 -- three changes, each behind its own parameter.
//
//  A. PSD_STREAM (default 0) -- THE 16-BRAM BUG.
//     This module declares exactly ONE 8192 x ACCUM_W array, which is 8 RAMB36
//     at the depth-forced 8K x 4 aspect.  Post-route it measured SIXTEEN.  The
//     reason is that it issued THREE accesses at THREE addresses in the same
//     clock -- read(rd_addr), write(bin_d1), read(lu_addr) -- and a RAMB36E2
//     has two ports, so Vivado REPLICATED the whole array and broadcast the
//     write.  2 x 8 = 16, exactly the measured number.
//
//     The surplus read was dead.  cwss_node_top leaves psd_valid/psd_bin/
//     psd_out unconnected, so the only surviving consumer of rd_data is
//     acc_next, used only when acq_v_d1.  During the whole N_m-clock READOUT
//     sweep this module performed a read nothing read -- in exactly the window
//     lu_en needs a port.
//
//     lu_en and acq_valid are provably disjoint: lu_en <- crt_valid/xr_req <-
//     ro_valid + ~24 clocks, and ro_valid is asserted only in S_RDOUT, while
//     acq_valid is asserted only in S_ACQ.  So with PSD_STREAM = 0 the two
//     reads share one port (rd_addr picks acq_bin or lu_addr) and the array
//     collapses to 1R + 1W -> 8 tiles.  -8 RAMB36 per node, -16 for M = 2,
//     with NO functional change.
//
//     DESIGN CONTRACT: with PSD_STREAM = 0 port A no longer sweeps ro_addr
//     during READOUT.  That is correct ONLY because the streaming outputs are
//     unconnected.  Set PSD_STREAM = 1 to restore the streaming half AND the
//     ro_addr read -- and pay the 8 tiles back.  The two cannot silently
//     diverge because both live in the same generate.
//
//  B. SAT_TRIM (default 1) -- WITHDRAWN in rev 17b.  See below.
//
//  C. RAM_PIPE (default 1) -- the BRAM output register.
//     The read below is a SINGLE registered read, so Vivado infers latency-1
//     with no DOUTB output register and pays ~1.06 ns of CLK->DOUT where
//     ~0.4 ns is available.  That is ~1.6 ns of the 4.206 ns cone measured at
//     the 200 MHz OOC point.  RAM_PIPE = 1 adds the second register stage so
//     the block's own output register is used.  Costs one clock on BOTH the
//     write-back and the port-B path; the write-back address pipeline tracks
//     it automatically and cwss_node_top drives
//         LU_LAT = 3 + LU_PIPE + RAM_PIPE
//     so producer and consumer cannot drift.
//
// -----------------------------------------------------------------------------
// REV 17b -- THE READOUT SATURATIONS ARE *NOT* UNREACHABLE.  Both are back,
// and neither is gated by SAT_TRIM any more.
//
// rev 16 removed them on this argument: "at P_active = 13, recip = 5041 and
// rd_data <= 13*(2^24-1) = 218,103,795, so 218,103,795 * 5041 >> 16 =
// 16,776,447 <= 2^24 - 1".  That is true -- for P_active = 13.  It is not
// true for every P_active, because recip_rom stores round(2^16/p), and for
// four values of p the rounding goes UP:
//
//     p   recip   max rd_data = p*(2^24-1)   (rd_data*recip)>>16   vs 2^24-1
//     6   10923         100,663,290              16,777,726          OVER by 511
//     9    7282         150,994,935              16,777,726          OVER by 511
//    10    6554         167,772,150              16,778,238          OVER by 1023
//    11    5958         184,549,365              16,777,726          OVER by 511
//
// R_MIN is 5 and PM is 13, so p = 6, 9, 10 and 11 are all reachable the moment
// Dynamic Coset Scaling stops early -- which is exactly the case the novelty
// exists to serve.  The stimulus in the current testbench never gets rd_data
// anywhere near 2^24-1, so the wrap was latent, not observed.  The companion
// case that WAS observed is the T = |.|1+|.|2+|.|3 wrap in cwss_node_top
// (rev 17b, MAG_EXT): same mistake, an analytic bound used to delete a guard.
//
// The rule this revision adopts: a guard may be removed only when the removal
// follows from DECLARED WIDTHS, not from a bound on signal values.  Three of
// those clamps cost about 3 LUT each.  model/check_rev17.py section 6 checks
// the table above exhaustively over every p and every extreme of rd_data.
//
// (sat_vec in cwss_node_top is different and stays trimmed: with
// VACC_W == VEC_W == 16 its input already cannot exceed the clamp, so there
// the removal IS a width argument, and SAT_TRIM still selects it.)
// -----------------------------------------------------------------------------
//
// ACCUM_W is now driven to 28 (was 32) from cwss_node_top's PACC_W: the
// reachable maximum is 13*(2^24-1) = 218,103,795 < 2^28, so bits 31:28 could
// never be non-zero.  -1 RAMB36.  Combined with PSD_STREAM = 0 this module
// goes 16 -> 7 RAMB36 per node.
// -----------------------------------------------------------------------------
module psd_accumulator#(
    parameter CWSS_NB    = 24,
    parameter ACCUM_W    = 28,
    parameter NM_LOG2    = 13,
    parameter LU_PIPE    = 1,  // 1 = register the x recip product (default)
    parameter PSD_STREAM = 0,  // 0 = drop the trimmed streaming half, share port
    parameter SAT_TRIM   = 1,  // kept for the interface; the readout clamps
                               // are unconditional again (REV 17b)
    parameter RAM_PIPE   = 1,  // 1 = use the BRAM's own output register
    parameter PSD_BRAM   = 1,  // 1 = INSTANTIATE the block RAM, do not infer it
    parameter RST_CTRL   = 1   // 1 = reset acq_v_p*/ro_v_p* (REV 18, see below)
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    // ---- ACQUIRE ---------------------------------------------------------
    input                           acq_valid,
    input      [NM_LOG2-1:0]        acq_bin,
    input                           acq_first_coset,
    input      [CWSS_NB-1:0]        energy_in,

    // ---- READOUT ---------------------------------------------------------
    input                           ro_valid,
    input      [NM_LOG2-1:0]        ro_addr,
    input      [3:0]                p_active,

    // Driven from inside the PSD_STREAM generate, so declared as nets rather
    // than as output reg -- one continuous assign per branch, never both.
    output                          psd_valid,
    output     [NM_LOG2-1:0]        psd_bin,
    output     [CWSS_NB-1:0]        psd_out,

    // ---- PORT B : Step 6 lookup ------------------------------------------
    input                           lu_en,
    input      [NM_LOG2-1:0]        lu_addr,
    output reg [CWSS_NB-1:0]        lu_data
);
    localparam DEPTH   = (1 << NM_LOG2);
    localparam RECIP_W = 17;
    localparam RD_LAT  = 1 + RAM_PIPE;   // clocks from rd_addr to rd_data

    wire [RECIP_W-1:0] recip;
    recip_rom #(.RECIP_W(RECIP_W)) u_recip (.p_in(p_active), .recip_out(recip));

    // ---- shared read address ---------------------------------------------
    // PSD_STREAM = 0 : ACQUIRE uses acq_bin, everything else uses lu_addr.
    // PSD_STREAM = 1 : legacy -- ACQUIRE uses acq_bin, READOUT sweeps ro_addr,
    //                  and the port-B lookup gets its own second read port.
    wire [NM_LOG2-1:0] rd_addr = acq_valid ? acq_bin
                                           : ((PSD_STREAM != 0) ? ro_addr : lu_addr);
    wire               rd_en   = (PSD_STREAM != 0) ? 1'b1 : (acq_valid | lu_en);

    // ---- read pipeline, RD_LAT deep --------------------------------------
    wire [ACCUM_W-1:0] rd_data;             // driven by the RAM instance below
    reg [NM_LOG2-1:0]  bin_p0,   bin_p1;
    reg                acq_v_p0, acq_v_p1;
    reg                ro_v_p0,  ro_v_p1;
    reg                first_p0, first_p1;
    reg [CWSS_NB-1:0]  ener_p0,  ener_p1;

    // -------------------------------------------------------------------------
    // REV 18 -- RST_CTRL.  The CONTROL half of this pipeline now has a real
    // reset.  It used to have only the `initial begin : POWER_UP` block that
    // sat further down this file, and that block is now deleted.
    //
    // Genus drops `initial` (VLOGPT-37), so acq_v_p* and ro_v_p* powered up X
    // in the gate netlist.  acq_v_d1 IS the block RAM's write enable and
    // ro_v_d1 IS the readout valid, so an X there is a write to an unknown
    // address with unknown data and a readout nobody can trust.  Same class of
    // bug as asic/patches/cordic_rotation.v -- read that header.
    //
    // The DATA half (bin_p*, ener_p*, first_p*) is deliberately left alone: it
    // shifts under the same enable at the same depth, so it is defined by the
    // time a reset-clean acq_v_d1 / ro_v_d1 first goes high.  4 flops per node
    // gain a reset pin.  RST_CTRL = 0 restores the old behaviour exactly.
    // -------------------------------------------------------------------------
    generate
    if (RST_CTRL != 0) begin : G_CTRL_RST
        always @(posedge sys_clk or negedge sys_nrst) begin
            if (!sys_nrst) begin
                acq_v_p0 <= 1'b0;  ro_v_p0 <= 1'b0;
                acq_v_p1 <= 1'b0;  ro_v_p1 <= 1'b0;
            end else if (sys_en) begin
                acq_v_p0 <= acq_valid;   ro_v_p0 <= ro_valid;
                acq_v_p1 <= acq_v_p0;    ro_v_p1 <= ro_v_p0;
            end
        end
    end else begin : G_CTRL_FREE
        always @(posedge sys_clk) begin
            if (sys_en) begin
                acq_v_p0 <= acq_valid;   ro_v_p0 <= ro_valid;
                acq_v_p1 <= acq_v_p0;    ro_v_p1 <= ro_v_p0;
            end
        end
    end
    endgenerate

    always @(posedge sys_clk) begin
        if (sys_en) begin
            bin_p0    <= rd_addr;
            first_p0  <= acq_first_coset;
            ener_p0   <= energy_in;
        end
    end

    always @(posedge sys_clk) begin
        if (sys_en) begin
            bin_p1   <= bin_p0;
            first_p1 <= first_p0;
            ener_p1  <= ener_p0;
        end
    end

    // names kept from rev 15 so nothing downstream has to change
    wire [NM_LOG2-1:0] bin_d1    = (RAM_PIPE != 0) ? bin_p1   : bin_p0;
    wire               acq_v_d1  = (RAM_PIPE != 0) ? acq_v_p1 : acq_v_p0;
    wire               ro_v_d1   = (RAM_PIPE != 0) ? ro_v_p1  : ro_v_p0;
    wire               first_d1  = (RAM_PIPE != 0) ? first_p1 : first_p0;
    wire [CWSS_NB-1:0] energy_d1 = (RAM_PIPE != 0) ? ener_p1  : ener_p0;

    wire [ACCUM_W-1:0] acc_next = first_d1
                                ? {{(ACCUM_W-CWSS_NB){1'b0}}, energy_d1}
                                : (rd_data + {{(ACCUM_W-CWSS_NB){1'b0}}, energy_d1});

    // -------------------------------------------------------------------------
    // REV 17 -- PSD_BRAM : the memory is INSTANTIATED, not inferred.
    //
    // rev 16 merged the two reads into one port (PSD_STREAM = 0) expecting the
    // array to collapse from 16 RAMB36 to 7.  Instead synthesis printed
    //
    //   WARNING [Synth 8-6849] Infeasible attribute ram_style = "block" set for
    //     RAM "accum_inst/ram_reg", trying to implement using LUTRAM
    //
    // and mapped the whole 8192 x 28 array to 512 x RAM64M8 = 4,096 LUTRAM per
    // node.  That is +5,391 LUT per node, +10,782 for M = 2 -- the ENTIRE
    // rev-16 LUT regression, and nothing else.
    //
    // The inference engine gave up because the merged read has a data-dependent
    // enable (acq_valid | lu_en) whose own fan-in passes through this array's
    // output, while the write data is a delayed function of the same read.  It
    // is a perfectly legal 1W + 1R simple-dual-port, but the heuristic cannot
    // see that, and ram_style is only a HINT -- Vivado is free to ignore it.
    //
    // So stop asking.  xilinx_simple_dual_port_2_clock_ram is the AMD template
    // already instantiated by every bf2i/bf2ii delay line in this design, where
    // it maps to block RAM on every single run.  Same storage, same latency,
    // zero inference risk:
    //
    //   RAM_PERFORMANCE = "HIGH_PERFORMANCE"  <-> RAM_PIPE = 1  (2-clock read)
    //   RAM_PERFORMANCE = "LOW_LATENCY"       <-> RAM_PIPE = 0  (1-clock read)
    //
    // 8192 x 28 at the depth-forced 8K x 4 aspect = 7 RAMB36 per node.
    //
    // PSD_BRAM = 0 restores the inferred array for comparison.
    // -------------------------------------------------------------------------
    // REV 17c -- power-up values for the CONTROL half of the address pipeline.
    // acq_v_* becomes the block RAM's write enable and ro_v_* the readout
    // valid; neither may be X out of reset.  The data half (bin_*, ener_*,
    // first_*) is intentionally left alone -- its X is masked by these.
    // REV 18: the `initial` that used to sit here is gone -- those four bits
    // now have a real reset, in the RST_CTRL block above.  Genus dropped the
    // `initial` (VLOGPT-37), which is why they powered up X in the netlist.

    wire wr_en = sys_en && acq_v_d1;

    // lu_mem carries the DEDICATED port-B result and exists only when
    // PSD_STREAM = 1.  It is declared out here, and driven from inside
    // whichever memory branch is active, so that the two configurations cannot
    // reference a storage array that the other one owns.  With PSD_STREAM = 0
    // it simply mirrors rd_data and costs nothing.
    wire [ACCUM_W-1:0] lu_mem;

    generate
    if (PSD_BRAM != 0) begin : G_PSD_BRAM
        xilinx_simple_dual_port_2_clock_ram #(
            .RAM_WIDTH       (ACCUM_W),
            .RAM_DEPTH       (DEPTH),
            .RAM_PERFORMANCE ((RAM_PIPE != 0) ? "HIGH_PERFORMANCE" : "LOW_LATENCY"),
            .INIT_FILE       ("")
        ) u_psd_ram (
            .clka   (sys_clk),
            .wea    (wr_en),
            .addra  (bin_d1),
            .dina   (acc_next),
            .clkb   (sys_clk),
            .enb    (sys_en && rd_en),
            // ASIC PORT -- was 1'b0.  On the FPGA that only meant "do not
            // reset the BRAM output register", which was harmless.  In the
            // ASIC memory wrapper rstb is ALSO the array's only reset, and a
            // constant 1'b0 leaves it tied permanently de-asserted: the
            // self-clearing pass never starts, clr_run stays X, and this array
            // -- the one the noise floor is measured from -- is never zeroed.
            // sigma^2 then comes out ~200x too high and nothing crosses the
            // CFAR threshold, with nothing in the log to say why.
            .rstb   (!sys_nrst),
            .regceb (sys_en),
            .addrb  (rd_addr),
            .doutb  (rd_data)
        );

        if (PSD_STREAM != 0) begin : G_LU_RAM
            // A second SDP array with the SAME writes.  This is the 2 x 7 tiles
            // that PSD_STREAM = 0 exists to avoid -- made explicit here instead
            // of appearing as a silent synthesis replication.
            xilinx_simple_dual_port_2_clock_ram #(
                .RAM_WIDTH       (ACCUM_W),
                .RAM_DEPTH       (DEPTH),
                .RAM_PERFORMANCE ((RAM_PIPE != 0) ? "HIGH_PERFORMANCE"
                                                  : "LOW_LATENCY"),
                .INIT_FILE       ("")
            ) u_psd_ram_lu (
                .clka   (sys_clk),
                .wea    (wr_en),
                .addra  (bin_d1),
                .dina   (acc_next),
                .clkb   (sys_clk),
                .enb    (sys_en && lu_en),
                // ASIC: a real reset -- see the note on the primary array above
                .rstb   (!sys_nrst),
                .regceb (sys_en),
                .addrb  (lu_addr),
                .doutb  (lu_mem)
            );
        end else begin : G_LU_SHARE
            assign lu_mem = rd_data;
        end
    end else begin : G_PSD_INFER
        (* ram_style = "block" *) reg [ACCUM_W-1:0] ram [0:DEPTH-1];
        reg [ACCUM_W-1:0] rd_i0, rd_i1;
        integer ii;
        initial for (ii = 0; ii < DEPTH; ii = ii + 1) ram[ii] = {ACCUM_W{1'b0}};
        always @(posedge sys_clk) begin
            if (sys_en) begin
                if (rd_en) rd_i0 <= ram[rd_addr];
                rd_i1 <= rd_i0;
                if (acq_v_d1) ram[bin_d1] <= acc_next;
            end
        end
        assign rd_data = (RAM_PIPE != 0) ? rd_i1 : rd_i0;

        if (PSD_STREAM != 0) begin : G_LU_INFER
            reg [ACCUM_W-1:0] lu_i0, lu_i1;
            always @(posedge sys_clk) begin
                if (sys_en) begin
                    if (lu_en) lu_i0 <= ram[lu_addr];
                    lu_i1 <= lu_i0;
                end
            end
            assign lu_mem = (RAM_PIPE != 0) ? lu_i1 : lu_i0;
        end else begin : G_LU_SHARE
            assign lu_mem = rd_data;
        end
    end
    endgenerate

    // -------------------------------------------------------------------------
    // Simulation-only guard for the PSD_STREAM = 0 disjointness contract.
    // Never synthesised; catches a start pulse that arrives before the previous
    // period's Step-6 lookups have drained.
    // -------------------------------------------------------------------------
    // synthesis translate_off
    always @(posedge sys_clk) begin
        if (sys_nrst && sys_en && (PSD_STREAM == 0) && acq_valid && lu_en)
            $display("%0t ERROR psd_accumulator: acq_valid and lu_en overlap -- the shared read port is aliased", $time);
    end
    // synthesis translate_on

    // ---- READOUT : Y_k / P_active ---------------------------------------
    generate
    if (PSD_STREAM != 0) begin : G_PSD_STREAM
        wire [ACCUM_W+RECIP_W-1:0] scaled = rd_data * recip;
        wire [ACCUM_W-1:0]         avg    = scaled[16 +: ACCUM_W];

        reg                 psd_valid_r;
        reg [NM_LOG2-1:0]   psd_bin_r;
        reg [CWSS_NB-1:0]   psd_out_r;

        always @(posedge sys_clk or negedge sys_nrst) begin
            if (!sys_nrst) begin
                psd_valid_r <= 1'b0;
                psd_bin_r   <= {NM_LOG2{1'b0}};
                psd_out_r   <= {CWSS_NB{1'b0}};
            end else if (sys_en) begin
                psd_valid_r <= ro_v_d1;
                psd_bin_r   <= bin_d1;
                // REV 17b: unconditional.  recip = round(2^16/p) rounds UP
                // for p = 6, 9, 10, 11, so avg can exceed 2^24-1.
                if (|avg[ACCUM_W-1:CWSS_NB])
                     psd_out_r <= {CWSS_NB{1'b1}};
                else psd_out_r <= avg[CWSS_NB-1:0];
            end
        end

        assign psd_valid = psd_valid_r;
        assign psd_bin   = psd_bin_r;
        assign psd_out   = psd_out_r;
    end else begin : G_NO_PSD_STREAM
        // The streaming half is unconnected at the parent, so it is REMOVED
        // rather than left for synthesis to trim -- that removal is what frees
        // the second read port and takes this module from 16 tiles to 7.
        assign psd_valid = 1'b0;
        assign psd_bin   = {NM_LOG2{1'b0}};
        assign psd_out   = {CWSS_NB{1'b0}};
    end
    endgenerate

    // ---- PORT B : random-access lookup for Step 6 ------------------------
    // PSD_STREAM = 0 : lu_raw IS the shared read result, same 1 + RAM_PIPE
    //                  latency the dedicated port had.
    // PSD_STREAM = 1 : legacy dedicated second read port.
    // Both configurations already resolved this inside the memory generate:
    // PSD_STREAM = 1 -> the dedicated port-B array, PSD_STREAM = 0 -> the
    // shared port-A result, both with the same 1 + RAM_PIPE latency.
    wire [ACCUM_W-1:0] lu_raw = lu_mem;

    wire [ACCUM_W+RECIP_W-1:0] lu_scaled_w = lu_raw * recip;

    reg  [ACCUM_W+RECIP_W-1:0] lu_scaled_q;   // -> DSP PREG when LU_PIPE = 1
    always @(posedge sys_clk) begin
        if (sys_en) lu_scaled_q <= lu_scaled_w;
    end

    wire [ACCUM_W+RECIP_W-1:0] lu_scaled = (LU_PIPE != 0) ? lu_scaled_q
                                                          : lu_scaled_w;
    wire [ACCUM_W-1:0]         lu_avg    = lu_scaled[16 +: ACCUM_W];

    always @(posedge sys_clk) begin
        if (sys_en) begin
            // REV 17b: unconditional.  See the header -- p = 6, 9, 10, 11.
            if (|lu_avg[ACCUM_W-1:CWSS_NB])
                 lu_data <= {CWSS_NB{1'b1}};
            else lu_data <= lu_avg[CWSS_NB-1:0];
        end
    end
endmodule
