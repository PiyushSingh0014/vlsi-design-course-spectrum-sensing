`timescale 1 ns/ 1 ps
// -----------------------------------------------------------------------------
// CORDIC-I : vectoring mode on the raw FFT bin -> phase of Y_k^(r).
// Latency = 18 clocks (1 pre-rotation + 16 stages + 1 output register).
// polar_converter must delay the energy path by exactly this many clocks.
// -----------------------------------------------------------------------------
module cordic_vectoring#(
    parameter IN_WIDTH    = 21,
    parameter PHASE_WIDTH = 16,
    parameter STAGES      = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    input      [IN_WIDTH-1:0]       din_r,
    input      [IN_WIDTH-1:0]       din_i,
    output reg [PHASE_WIDTH-1:0]    phase_out
);
// -----------------------------------------------------------------------------
//  ASIC PATCH -- cordic_vectoring.v.  Same single change as asic/patches/cordic.v,
//  and it matters MORE here.
//
//  cordic.v is only instantiated when TW_ROM = 0.  cordic_vectoring is
//  instantiated by polar_converter unconditionally, on every node, in every
//  configuration -- it is the block that turns an FFT bin into the PHASE that
//  the multi-lag accumulator, the phase-zone ladder and the CRT unit all work
//  on.  With `rot` undriven, z stays at its stage-0 value, every measured
//  phase collapses to 0 or +/-pi, and the four novelties downstream are
//  computing on a constant.
//
//  `initial` on an array is an INIT string on Xilinx and nothing at all in
//  Genus (ELABUTL-125, "Undriven bits of signal 'rot[0]'").  Read-only table
//  -> `wire` array with continuous drivers.  Identical values, identical
//  order, identical simulation.  Nothing else in the file changes.
// -----------------------------------------------------------------------------
    wire [15:0] rot [0:15];

    assign rot[0]  = 16'h2000;  assign rot[1]  = 16'h12e4;
    assign rot[2]  = 16'h09fb;  assign rot[3]  = 16'h0511;
    assign rot[4]  = 16'h028b;  assign rot[5]  = 16'h0145;
    assign rot[6]  = 16'h00a3;  assign rot[7]  = 16'h0051;
    assign rot[8]  = 16'h0028;  assign rot[9]  = 16'h0014;
    assign rot[10] = 16'h000a;  assign rot[11] = 16'h0005;
    assign rot[12] = 16'h0003;  assign rot[13] = 16'h0002;
    assign rot[14] = 16'h0001;  assign rot[15] = 16'h0000;

    localparam INT_W = IN_WIDTH + 2;

    reg signed [INT_W-1:0]       x [0:STAGES];
    reg signed [INT_W-1:0]       y [0:STAGES];
    reg signed [PHASE_WIDTH-1:0] z [0:STAGES];

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            if ($signed(din_r) < 0) begin
                x[0] <= -$signed(din_r);
                y[0] <= -$signed(din_i);
                z[0] <= 16'h8000;              // +/- pi, wraps correctly in 2's complement
            end else begin
                x[0] <= $signed(din_r);
                y[0] <= $signed(din_i);
                z[0] <= 16'h0000;
            end
        end
    end

    genvar i;
    generate
        for (i = 0; i < STAGES; i = i + 1) begin : cordic_stages
            always @(posedge sys_clk or negedge sys_nrst) begin
                if (!sys_nrst) begin
                    x[i+1] <= 0; y[i+1] <= 0; z[i+1] <= 0;
                end else if (sys_en) begin
                    if (y[i] >= 0) begin
                        x[i+1] <= x[i] + (y[i] >>> i);
                        y[i+1] <= y[i] - (x[i] >>> i);
                        z[i+1] <= z[i] + rot[i];
                    end else begin
                        x[i+1] <= x[i] - (y[i] >>> i);
                        y[i+1] <= y[i] + (x[i] >>> i);
                        z[i+1] <= z[i] - rot[i];
                    end
                end
            end
        end
    endgenerate

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) phase_out <= 0;
        else if (sys_en) phase_out <= z[STAGES];
    end
endmodule
