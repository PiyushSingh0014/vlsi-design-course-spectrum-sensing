`timescale 1 ns / 1 ps
// -----------------------------------------------------------------------------
// CORDIC rotation mode: phase -> unit vector.
// Implements  x = Re{R}/|R| ,  y = Im{R}/|R|   (HE-MCWSS Algorithm, Step 2)
// The seed (622,0) times the CORDIC gain 1.64676 yields a constant magnitude of
// ~1024, i.e. a unit vector in Q6.10.  UNIT_SCALE documents that magnitude.
// Latency = ITER + 1 clocks (1 pre-rotation + ITER stages).
// -----------------------------------------------------------------------------
// REV 16 -- ITER is now a parameter, and the default is 11, not 16.
//
// The iteration count was hard-coded in three places (the [0:16] arrays, the
// for-loop bound, and get_atan's 4-bit index).  Sweeping a bit-accurate model
// of this engine over all 65,536 phases gives, against the ideal 1024*e^{j phi}:
//
//     iterations   RMS err (LSB of 1024)   max err
//         16             2.84               12.27     <- as built
//         14             2.63                9.45
//         12             2.37                7.56
//         11             2.29                7.00     <- best
//         10             2.35                7.00
//          9             2.98                7.92
//
// More iterations make the answer WORSE past 11.  The mechanism is that
// ">>> i" truncates toward -infinity, injecting a -0.5 LSB bias per iteration
// INDEPENDENTLY of i, so the bias grows linearly while the angular residual
// shrinks geometrically.  Re-running with rounding shifts drops the RMS floor
// to 1.24 and it saturates at N = 11, which confirms the mechanism.
//
// The gain does NOT need re-tuning: prod sqrt(1 + 4^-i) is 1.6467602 at N = 16
// and 1.6467600 at N = 11, so the ideal SEED is 622 for every N >= 7.
//
// DATA_W is driven to 12 (was 16) from cwss_node_top's ROT_W: the measured
// maximum |x| or |y| at ANY stage over all phases is 1032, which needs 12 bits
// signed.  The four surplus bits were paid on 2 words x (ITER+1) registers.
// -----------------------------------------------------------------------------
// ASIC PATCH (rev 18) -- RST_VALID.  Shadows rtl/cordic_rotation.v.
//
//  WHY THIS FILE EXISTS.  rtl/cordic_rotation.v carried
//      initial begin : POWER_UP   ... valid_pipe[pu] = 0; bin_pipe[pu] = 0; ...
//  which is an FF/SRL INIT string on Xilinx and NOTHING AT ALL in Genus, which
//  reports VLOGPT-37 and drops it.  valid_pipe[1..ITER] was then left with no
//  reset of any kind, so in the gate netlist it powered up X -- and the comment
//  on that block said exactly what it would cost:
//      pu_valid_out <= valid_d1 && above_cfar && above_floor
//  X && 1 is X, so an unknown enters the detection list.  Post-synthesis GLS
//  returned 12 detections instead of 5, every one with agree = 0.  RTL
//  simulation never caught it, because RTL simulation executes `initial`.
//
//  THE FIX, in two parts.
//
//   1. valid_pipe is split out of the shared always block and given -- alone --
//      an asynchronous reset.  See the generate loop below.
//
//   2. The `initial` is DELETED rather than left in place beside the reset.
//      Leaving it would keep RTL simulation optimistic about bin_pipe, x, y
//      and z, which is the property that hid this bug for the whole port.  With
//      it gone, the RTL run shows the SAME power-up X the netlist will, so
//      `sh asic/sim/run_sim.sh rtl` is a twelve-second test of the claim below
//      instead of an hour-long one.
//
//  WHY ONLY valid_pipe NEEDS THE RESET.  bin_pipe, x, y and z shift under the
//  same enable, at the same depth, from the same reset-clean stage 0.  So the
//  moment valid_pipe[ITER] first goes high, the bin and the vector that entered
//  stage 0 with it have finished the same ITER-stage walk and are defined.
//  Keeping them reset-free is what keeps the FPGA SRL inference and the ASIC
//  flop count where they were.
//
//  COST: ITER flops per instance gain a reset pin.  3 instances per node x 2
//  nodes x 11 = 66 flops out of 57,434.  No flop is added; DFF becomes DFFR.
//
//  RST_VALID = 0 restores the reset-free chain byte for byte, so the two can be
//  compared and cannot silently diverge.  It is NOT the default, and with the
//  `initial` gone it is a configuration that GLS is expected to FAIL -- which
//  is the point of keeping it.
// -----------------------------------------------------------------------------
module cordic_rotation#(
    parameter DATA_W     = 12,
    parameter PHASE_W    = 16,
    parameter ITER       = 11,
    parameter UNIT_SCALE = 1024,
    parameter SEED       = 622,       // round(UNIT_SCALE / 1.64676)
    parameter RST_VALID  = 1          // 1 = reset the valid chain (see above)
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    input                           valid_in,
    input      [12:0]               bin_idx_in,
    input      [PHASE_W-1:0]        phase_in,
    output                          valid_out,
    output     [12:0]               bin_idx_out,
    output signed [DATA_W-1:0]      vector_x_out,
    output signed [DATA_W-1:0]      vector_y_out
);
    reg signed [DATA_W-1:0]  x [0:ITER];
    reg signed [DATA_W-1:0]  y [0:ITER];
    reg signed [PHASE_W-1:0] z [0:ITER];
    reg [12:0]               bin_pipe [0:ITER];
    reg                      valid_pipe [0:ITER];

    // -------------------------------------------------------------------------
    // REV 18 -- THE `initial` IS GONE.  It used to read:
    //
    //     initial begin : POWER_UP                     <-- deleted
    //         for (pu = 0; pu <= ITER; pu = pu + 1) begin
    //             valid_pipe[pu] = 1'b0;  bin_pipe[pu] = 13'd0;
    //         end
    //     end
    //
    // On Xilinx that is an FF/SRL INIT attribute and it really is there.  Genus
    // reports VLOGPT-37 and drops it, so it was a power-up value that existed
    // in RTL simulation and nowhere else -- which is precisely why every RTL
    // run passed while the gate netlist produced 12 detections instead of 5.
    //
    // valid_pipe now has a real reset (see the generate loop below).  bin_pipe
    // deliberately does NOT, and no longer has an `initial` either, so RTL
    // simulation shows the SAME X on it that the gate netlist will.  That is
    // the point: if the masking argument is wrong, the RTL run says so in
    // twelve seconds instead of the gate run saying so in an hour.
    // -------------------------------------------------------------------------

    function [15:0] get_atan;
        input [4:0] index;
        begin
            case (index)
                0:  get_atan = 16'd8192; 1:  get_atan = 16'd4836;
                2:  get_atan = 16'd2555; 3:  get_atan = 16'd1297;
                4:  get_atan = 16'd651;  5:  get_atan = 16'd326;
                6:  get_atan = 16'd163;  7:  get_atan = 16'd81;
                8:  get_atan = 16'd41;   9:  get_atan = 16'd20;
                10: get_atan = 16'd10;   11: get_atan = 16'd5;
                12: get_atan = 16'd3;    13: get_atan = 16'd1;
                14: get_atan = 16'd1;    15: get_atan = 16'd0;
                default: get_atan = 16'd0;
            endcase
        end
    endfunction

    // STAGE 0 : quadrant pre-rotation, keeps |z| <= 90 deg
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_pipe[0] <= 0; bin_pipe[0] <= 0;
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            valid_pipe[0] <= valid_in;
            bin_pipe[0]   <= bin_idx_in;
            if ($signed(phase_in) > 16384) begin
                x[0] <= 0; y[0] <= SEED[DATA_W-1:0];  z[0] <= $signed(phase_in) - 16384;
            end else if ($signed(phase_in) < -16384) begin
                x[0] <= 0; y[0] <= -SEED[DATA_W-1:0]; z[0] <= $signed(phase_in) + 16384;
            end else begin
                x[0] <= SEED[DATA_W-1:0]; y[0] <= 0;  z[0] <= phase_in;
            end
        end
    end

    genvar i;
    generate
        for (i = 0; i < ITER; i = i + 1) begin : cordic_stages

            // ---- the VALID chain.  One driver per stage: exactly one of the
            //      two branches below is elaborated, so valid_pipe[i+1] is
            //      single-driven either way.
            if (RST_VALID != 0) begin : G_VRST
                always @(posedge sys_clk or negedge sys_nrst) begin
                    if (!sys_nrst)   valid_pipe[i+1] <= 1'b0;
                    else if (sys_en) valid_pipe[i+1] <= valid_pipe[i];
                end
            end else begin : G_VFREE
                always @(posedge sys_clk) begin
                    if (sys_en) valid_pipe[i+1] <= valid_pipe[i];
                end
            end

            // ---- the DATAPATH.  Unchanged, and deliberately reset-free.
            always @(posedge sys_clk) begin
                if (sys_en) begin
                    bin_pipe[i+1]   <= bin_pipe[i];
                    if (z[i] >= 0) begin
                        x[i+1] <= x[i] - (y[i] >>> i);
                        y[i+1] <= y[i] + (x[i] >>> i);
                        z[i+1] <= z[i] - get_atan(i);
                    end else begin
                        x[i+1] <= x[i] + (y[i] >>> i);
                        y[i+1] <= y[i] - (x[i] >>> i);
                        z[i+1] <= z[i] + get_atan(i);
                    end
                end
            end
        end
    endgenerate

    assign valid_out    = valid_pipe[ITER];
    assign bin_idx_out  = bin_pipe[ITER];
    assign vector_x_out = x[ITER];
    assign vector_y_out = y[ITER];
endmodule
