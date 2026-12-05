`timescale 1 ns / 1 ps
// -----------------------------------------------------------------------------
// CORDIC-III : vectoring mode on the accumulated coordinate pair.
//   magnitude_out = 1.64676 * sqrt(x^2 + y^2)     -> HE-MCWSS test statistic
//   angle_out     = atan2(y, x)                   -> phi_k
//
// FIX vs. original: the datapath now carries GUARD extra bits so the 1.64676
// CORDIC gain cannot wrap a full-scale accumulator value, and magnitude_out
// saturates instead of aliasing to a small number (a wrap used to turn the
// strongest detections into sub-threshold values).
// Latency = ITER + 2 clocks (1 pre-rotation + ITER stages + 1 output register).
// -----------------------------------------------------------------------------
// REV 16 -- ITER is now a parameter, and the default is 11, not 16.
//
// A bit-accurate sweep of this engine over its true dynamic range gives:
//
//     iterations   max |.| rel. error   max angle error (LSB of 65536)
//         16            0.820 %                 29.6      <- as built
//         12            0.473 %                 24.6
//         11            0.386 %                 19.6      <- best
//         10            0.341 %                 27.0
//
// Same mechanism as cordic_rotation: ">>> i" truncates toward -infinity and
// injects a -0.5 LSB bias per iteration independently of i, so past N = 11 the
// bias beats the shrinking angular residual and MORE iterations are WORSE on
// both outputs.
//
// Consumed precision, for the record:
//   magnitude_out -> mag_sum -> compared against a 16-bit gamma_th.  0.39 % is
//     8 effective bits, far past what a CFAR compare against a von-Mises ROM
//     threshold can resolve.
//   angle_out -> the CRT ladder, whose documented lag-1 error budget is
//     +/-1424 LSB and whose MEASURED physical error is +/-1700 LSB.  A CORDIC
//     angle error of 19.6 LSB is ~87x smaller than the error already present.
//
// INT_W = DATA_W + GUARD = 18 is right-sized and stays: the measured maximum
// intermediate is 35,878, which needs 17 bits signed.
// -----------------------------------------------------------------------------
// ASIC PATCH (rev 18) -- RST_VALID.  Shadows rtl/cordic_vectoring_two.v.
//
//  Identical cause, identical fix, to asic/patches/cordic_rotation.v -- read
//  that header first.  The `initial begin : POWER_UP` block this file used to
//  carry was dropped by Genus (VLOGPT-37), leaving valid_pipe[1..ITER] with no
//  reset, so it powered up X in the gate netlist and an unknown reached
//      pu_valid_out <= valid_d1 && above_cfar && above_floor
//  This instance is the worse of the two: its valid_pipe[ITER] is what clocks
//  valid_out / bin_idx_out / magnitude_out / angle_out out of the final
//  register below, so the X arrives at pu_detection_unit WITH a magnitude and
//  a bin index attached.  That is a fully-formed spurious detection.
//
//  Only valid_pipe gets the reset.  x, y, z and bin_pipe shift under the same
//  enable at the same depth from the same reset-clean stage 0, so they are
//  defined by the time a reset-clean valid_pipe[ITER] first goes high.
//
//  The `initial` is deleted here too, for the reason given in
//  asic/patches/cordic_rotation.v: leaving it would keep RTL simulation
//  optimistic about exactly the signals whose masking is being claimed.
//
//  COST: 2 instances per node x 2 nodes x 11 = 44 flops gain a reset pin.
//
//  RST_VALID = 0 restores the reset-free chain byte for byte.  It is NOT the
//  default.
// -----------------------------------------------------------------------------
module cordic_vectoring_two#(
    parameter DATA_W  = 16,
    parameter PHASE_W = 16,
    parameter ITER    = 11,
    parameter GUARD   = 2,
    parameter RST_VALID = 1           // 1 = reset the valid chain (see above)
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    input                           valid_in,
    input      [12:0]               bin_idx_in,
    input  signed [DATA_W-1:0]      x_in,
    input  signed [DATA_W-1:0]      y_in,
    output reg                      valid_out,
    output reg [12:0]               bin_idx_out,
    output reg [DATA_W-1:0]         magnitude_out,
    output reg signed [PHASE_W-1:0] angle_out
);
    localparam INT_W = DATA_W + GUARD;

    reg signed [INT_W-1:0]   x [0:ITER];
    reg signed [INT_W-1:0]   y [0:ITER];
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

    wire signed [INT_W-1:0] x_ext = {{GUARD{x_in[DATA_W-1]}}, x_in};
    wire signed [INT_W-1:0] y_ext = {{GUARD{y_in[DATA_W-1]}}, y_in};

    // STAGE 0 : force the vector into the +X half plane
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_pipe[0] <= 0; bin_pipe[0] <= 0;
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            valid_pipe[0] <= valid_in;
            bin_pipe[0]   <= bin_idx_in;
            if (x_ext < 0) begin
                if (y_ext >= 0) begin       // Q2
                    x[0] <= y_ext;  y[0] <= -x_ext; z[0] <= 16384;
                end else begin              // Q3
                    x[0] <= -y_ext; y[0] <= x_ext;  z[0] <= -16384;
                end
            end else begin                  // Q1 / Q4
                x[0] <= x_ext; y[0] <= y_ext; z[0] <= 0;
            end
        end
    end

    genvar i;
    generate
        for (i = 0; i < ITER; i = i + 1) begin : cordic_vectoring_stages

            // ---- the VALID chain.  One driver per stage: exactly one of the
            //      two branches below is elaborated.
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
                    if (y[i] >= 0) begin
                        x[i+1] <= x[i] + (y[i] >>> i);
                        y[i+1] <= y[i] - (x[i] >>> i);
                        z[i+1] <= z[i] + get_atan(i);
                    end else begin
                        x[i+1] <= x[i] - (y[i] >>> i);
                        y[i+1] <= y[i] + (x[i] >>> i);
                        z[i+1] <= z[i] - get_atan(i);
                    end
                end
            end
        end
    endgenerate

    localparam signed [INT_W-1:0] MAG_MAX = {{(GUARD+1){1'b0}}, {(DATA_W-1){1'b1}}};

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out     <= 0;
            bin_idx_out   <= 0;
            magnitude_out <= 0;
            angle_out     <= 0;
        end else if (sys_en) begin
            valid_out   <= valid_pipe[ITER];
            bin_idx_out <= bin_pipe[ITER];
            if (x[ITER] <= 0)            magnitude_out <= {DATA_W{1'b0}};
            else if (x[ITER] > MAG_MAX)  magnitude_out <= {1'b0, {(DATA_W-1){1'b1}}};
            else                         magnitude_out <= x[ITER][DATA_W-1:0];
            angle_out <= z[ITER];
        end
    end
endmodule
