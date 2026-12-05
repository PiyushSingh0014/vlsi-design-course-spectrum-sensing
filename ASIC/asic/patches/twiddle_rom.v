`timescale 1 ns/ 1 ps
// -----------------------------------------------------------------------------
// REV 17 -- twiddle_rom : a drop-in replacement for cordic.v.
//
// WHY.  Two thirds of this design's LUTs are CORDIC, and six of the thirteen
// engines per node exist only to produce cos/sin of a twiddle phase.  After
// rev 16's TW_ITER = 12 they still measure ~600 LUT and ~590 FF each --
// 3,600 LUT and 3,540 FF per node, 7,200 and 7,080 for M = 2.  The 2016
// baseline generates its twiddles from a quarter-wave ROM; this is that.
//
// WHY IT IS BIT-EXACT, AND NOT "ACCURATE ENOUGH".
//
//  1. cordic.v only ever rotates through the FIRST QUADRANT.  Its stage 0 loads
//         z[0] <= {3'b0, phase_in[13:0]}      quadrant[0] <= phase_in[15:14]
//     so the iteration sees phase_in[13:0] and nothing else, and the output map
//     at the end applies sign flips and an x<->y swap chosen by quadrant.  The
//     CORDIC's approximation error is therefore EXACTLY quarter-wave symmetric
//     by construction -- not approximately, structurally.
//
//  2. So a table of the first-quadrant results, plus the same output map, is
//     the same function.  This file fills that table in an elaboration-time
//     `initial` block that runs THE SAME ARITHMETIC AS cordic.v -- same 17-bit
//     signed registers, same rot[] constants, same truncating >>>, same
//     stage-1 special case.  The table is not a model of the CORDIC; it is the
//     CORDIC, unrolled at elaboration.  There is no golden file to drift, no
//     Python model to be wrong, and no tolerance to argue about.
//
//  3. LATENCY IS PRESERVED.  cordic.v takes pipeline + 2 clocks.  The ROM path
//     is 4 (address register, memory, output register, quadrant map), so the
//     address is delayed by LAT - 4 first.  That delay is a reset-free shift
//     register, so it maps to SRL16E/SRL32E at ~1 LUT per bit.  Every
//     compensation constant in the design -- cordic_rdy_cnt, cordic_init_cnt,
//     TW_LOOKAHEAD -- keeps the value it has today.
//
// SIZING.  Each instance is told how many low bits of phase_in are always zero
// (LSB_ZEROS), so the table only holds the addresses that instance can ask for:
//
//   twiddle_mod stage s : phase_in = {phase_cnt, zeros}, cordic_bw = 2(s+1)
//                         LSB_ZEROS = 16 - cordic_bw,  depth = 2^(14-LSB_ZEROS)
//   r22sdf_8192pt front : phase_in = -{adv_cnt[11:0], 3'b000}
//                         LSB_ZEROS = 3,               depth = 2048
//
//   stage 1  ->     4 x 34 b   logic
//   stage 2  ->    16 x 34 b   logic
//   stage 3  ->    64 x 34 b   distributed ROM
//   stage 4  ->   256 x 34 b   1 x RAMB18
//   stage 5  ->  1024 x 34 b   1 x RAMB36  (1K x 36 -- an exact fit)
//   front    ->  2048 x 34 b   2 x RAMB36
//
// Roughly 3 RAMB36 + 1 RAMB18 per node in exchange for ~3,600 LUT and ~3,540
// FF per node.
//
// WARM-UP.  cordic.v resets its whole pipeline to zero, so it emits (0,0) for
// its first pipeline+2 clocks.  This ROM resets only the address register, the
// quadrant delay and the output register; the SRL and the memory registers get
// a power-up INIT of zero instead.  So the two differ for the first ~14 clocks
// after reset -- in a window that ends 1,000+ clocks before cordic_rdy lets any
// of it reach the datapath.  What matters is that neither drives X.
//
// TW_ROM = 0 at the top level puts the six CORDICs back, unchanged.
// -----------------------------------------------------------------------------
module twiddle_rom#(
    parameter pipeline  = 12,   // iterations the equivalent cordic would run
    parameter LSB_ZEROS = 4     // low bits of phase_in guaranteed zero
)(
    input               sys_clk,
    input               sys_nrst,
    input               sys_en,
    input   [15 : 0]    phase_in,
    output  [16 : 0]    eps,
    output  [16 : 0]    sin,
    output  [16 : 0]    cos
);
    localparam const_k   = 16'h9b74;              // 0.607253 * 2^16
    localparam IDX_W     = 14 - LSB_ZEROS;        // first-quadrant index width
    localparam DEPTH     = (1 << IDX_W);
    localparam LAT       = pipeline + 2;          // cordic.v's true latency
    localparam PRE       = LAT - 4;               // address-side padding

    // CONSTRAINT: pipeline >= 2, i.e. LAT >= 4, because the ROM path itself is
    // 4 clocks and PRE can only pad, never shorten.  Every instance in this
    // design runs at pipeline = TW_ITER = 12 (PRE = 10), and the legacy value
    // 16 gives PRE = 14.  Below 2 you would have to drop a register from the
    // ROM path instead, so keep TW_ROM = 0 there.

    // ---- the same atan table cordic.v uses --------------------------------
    function [15:0] rot_c;
        input integer j;
        begin
            case (j)
                0:  rot_c = 16'h2000; 1:  rot_c = 16'h12e4;
                2:  rot_c = 16'h09fb; 3:  rot_c = 16'h0511;
                4:  rot_c = 16'h028b; 5:  rot_c = 16'h0145;
                6:  rot_c = 16'h00a3; 7:  rot_c = 16'h0051;
                8:  rot_c = 16'h0028; 9:  rot_c = 16'h0014;
                10: rot_c = 16'h000a; 11: rot_c = 16'h0005;
                12: rot_c = 16'h0003; 13: rot_c = 16'h0002;
                14: rot_c = 16'h0001; 15: rot_c = 16'h0000;
                default: rot_c = 16'h0000;
            endcase
        end
    endfunction

    // -------------------------------------------------------------------------
    //  ASIC PATCH -- twiddle_rom.v.  The table is unchanged.  WHERE IT LIVES is.
    //
    //  The original filled `tw_tab` -- a `reg` array -- from an `initial` block
    //  and never wrote it again.  Vivado turns that into the BRAM's INIT_xx
    //  strings, so on the FPGA the table is genuinely in the bitstream.  Genus
    //  has nowhere to put it, ignores the `initial`, and leaves the array with
    //  no driver at all:
    //
    //      Warning : Undriven signal detected. [ELABUTL-125]
    //              : Undriven bits of signal 'tw_tab[0]' ...
    //
    //  Undriven synthesises to constant zero, so every twiddle factor in the
    //  FFT would be (0,0) in silicon while simulating perfectly in Xcelium --
    //  because RTL simulation runs `initial` and synthesis does not.  This is
    //  the same defect class as cordic.v's `rot[]` and von_mises_rom.v's
    //  `rom_data[]`; see asic/docs/ASIC_FLOW.md section 3b.
    //
    //  THE FIX.  Exactly the same arithmetic, moved out of `initial` and into a
    //  constant function, then evaluated per entry in a `localparam` inside a
    //  generate loop.  A localparam initialiser is an elaboration-time context,
    //  so the function is FOLDED, not built: you get DEPTH constant nets, not
    //  DEPTH copies of a CORDIC.  The claim the original header makes -- "the
    //  table is not a model of the CORDIC, it IS the CORDIC, unrolled at
    //  elaboration" -- is preserved literally: the loop body below is the same
    //  code, character for character, that the `initial` block ran.
    //
    //  NOTE ON WHETHER YOU WANT THIS MODULE AT ALL.  On the FPGA, TW_ROM = 1
    //  trades ~3,600 LUT + ~3,540 FF per node for ~3 RAMB36 + 1 RAMB18, and
    //  block RAM was free.  In 45 nm standard cells nothing is free: 3,412
    //  entries x 34 bits is ~116 kbit of constants per node, and there is no
    //  BRAM to hide it in.  TW_ROM = 0 -- the plain CORDIC, which is the
    //  FPGA-original path -- is almost certainly the right ASIC answer.  That
    //  is a one-line change at the top of asic/rtl/cwss_m2_asic_top.v, and it
    //  is a SEPARATE experiment: run the golden configuration through first,
    //  read the area report, then flip it and re-simulate.  This patch exists
    //  so that whichever way you go, the netlist matches the simulation.
    // -------------------------------------------------------------------------

    // ---- the table : cordic.v, unrolled at elaboration --------------------
    // Stored as {x, y}; the runtime quadrant map turns that into cos/sin.
    // Local variables live inside the function, so nothing here can survive
    // elaboration as a stray net.
    function [33:0] tw_entry;
        input integer a;
        integer            j;
        reg        [13:0]  ph14;               // phase_in[13:0] for this entry
        reg signed [16:0]  xs, ys, zs, xn, yn, zn;
        begin
            // z[0] <= {3'b0, phase_in[13:0]}, x[0] <= {1'b0, const_k}, y[0] <= 0
            ph14 = a << LSB_ZEROS;             // 32-bit shift, then truncate to 14
            xs = $signed({1'b0, const_k});
            ys = 17'sd0;
            zs = $signed({3'b000, ph14});

            // stage 1 : shift of zero, so x +/- y directly (cordic.v lines 61-79)
            if (zs[16]) begin
                xn = xs + ys;  yn = xs - ys;  zn = zs + $signed({1'b0, rot_c(0)});
            end else begin
                xn = xs - ys;  yn = xs + ys;  zn = zs - $signed({1'b0, rot_c(0)});
            end
            xs = xn;  ys = yn;  zs = zn;

            // stages 2 .. pipeline (cordic.v lines 81-104)
            for (j = 2; j <= pipeline; j = j + 1) begin
                if (zs[16]) begin
                    xn = xs + (ys >>> (j-1));
                    yn = ys - (xs >>> (j-1));
                    zn = zs + $signed({1'b0, rot_c(j-1)});
                end else begin
                    xn = xs - (ys >>> (j-1));
                    yn = ys + (xs >>> (j-1));
                    zn = zs - $signed({1'b0, rot_c(j-1)});
                end
                xs = xn;  ys = yn;  zs = zn;
            end

            tw_entry = {xs, ys};
        end
    endfunction

    wire [33:0] tw_tab [0:DEPTH-1];

    genvar ga;
    generate
        for (ga = 0; ga < DEPTH; ga = ga + 1) begin : G_TW_TAB
            //  localparam initialiser == constant expression == elaboration
            //  time.  This is the line that makes the table foldable rather
            //  than synthesisable; do not turn it into `assign tw_tab[ga] =
            //  tw_entry(ga);`, which asks the tool to BUILD a CORDIC per entry
            //  and only then constant-propagate it away.
            localparam [33:0] TW_E = tw_entry(ga);
            assign tw_tab[ga] = TW_E;
        end
    endgenerate

    // ---- address-side padding so the total latency is unchanged -----------
    wire [IDX_W-1:0] idx_c  = phase_in[13 : LSB_ZEROS];
    wire [1:0]       quad_c = phase_in[15:14];

    wire [IDX_W-1:0] idx_d;
    wire [1:0]       quad_d;

    generate
        if (PRE > 0) begin : G_PRE
            // reset-free -> SRL16E/SRL32E, about one LUT per bit
            reg [IDX_W-1:0] idx_sr  [0:PRE-1];
            reg [1:0]       quad_sr [0:PRE-1];
            integer k;
            // Power-up state, NOT a reset: SRL16E/SRL32E carry an INIT
            // attribute, so this costs nothing and still infers an SRL.  It is
            // here so the warm-up window drives zeros rather than X in
            // simulation -- an X out of an uninitialised shift register would
            // index tw_tab and propagate into the FFT before cordic_rdy.
            integer ki;
            initial for (ki = 0; ki < PRE; ki = ki + 1) begin
                idx_sr[ki]  = {IDX_W{1'b0}};
                quad_sr[ki] = 2'b00;
            end
            always @(posedge sys_clk) begin
                if (sys_en) begin
                    idx_sr[0]  <= idx_c;
                    quad_sr[0] <= quad_c;
                    for (k = 1; k < PRE; k = k + 1) begin
                        idx_sr[k]  <= idx_sr[k-1];
                        quad_sr[k] <= quad_sr[k-1];
                    end
                end
            end
            assign idx_d  = idx_sr[PRE-1];
            assign quad_d = quad_sr[PRE-1];
        end else begin : G_NO_PRE
            assign idx_d  = idx_c;
            assign quad_d = quad_c;
        end
    endgenerate

    // ---- 1 : address register ---------------------------------------------
    reg [IDX_W-1:0] idx_q;
    reg [1:0]       quad_q1, quad_q2, quad_q3;
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            idx_q <= {IDX_W{1'b0}};
            quad_q1 <= 2'b00; quad_q2 <= 2'b00; quad_q3 <= 2'b00;
        end else if (sys_en) begin
            idx_q   <= idx_d;
            quad_q1 <= quad_d;      // travels with the address
            quad_q2 <= quad_q1;     // ... through the memory
            quad_q3 <= quad_q2;     // ... and the output register
        end
    end

    // ---- 2 : the memory ----------------------------------------------------
    // Exactly one read port, no write port -- a plain synchronous ROM, which is
    // the one memory shape Vivado's inference engine never argues with.  (The
    // rev-16 psd_accumulator failure was a 1W+1R with a data-dependent enable;
    // nothing like that here.)  Initialised for the same X-avoidance reason as
    // the shift register above, exactly as the AMD SDP template does it.
    reg [33:0] tab_q = 34'd0;
    always @(posedge sys_clk) if (sys_en) tab_q <= tw_tab[idx_q];

    // ---- 3 : output register (this is what makes it a block RAM) ----------
    reg [33:0] tab_qq = 34'd0;
    always @(posedge sys_clk) if (sys_en) tab_qq <= tab_q;

    wire signed [16:0] x_r = tab_qq[33:17];
    wire signed [16:0] y_r = tab_qq[16:0];

    // ---- 4 : the quadrant map, byte for byte cordic.v lines 145-171 -------
    reg signed [16:0] cos_r, sin_r;
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            cos_r <= 17'sd0;
            sin_r <= 17'sd0;
        end else if (sys_en) begin
            case (quad_q3)
                2'b00: begin cos_r <=  x_r; sin_r <=  y_r; end
                2'b01: begin cos_r <= -y_r; sin_r <=  x_r; end
                2'b10: begin cos_r <= -x_r; sin_r <= -y_r; end
                2'b11: begin cos_r <=  y_r; sin_r <= -x_r; end
            endcase
        end
    end

    assign cos = cos_r;
    assign sin = sin_r;
    assign eps = 17'sd0;      // unconnected at every call site in this design
endmodule
