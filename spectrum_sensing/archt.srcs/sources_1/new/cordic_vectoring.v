`timescale 1 ns/ 1 ps

module cordic_vectoring#(
    parameter IN_WIDTH = 21,
    parameter PHASE_WIDTH = 16,
    parameter STAGES = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    
    input      [IN_WIDTH-1:0]       din_r, // I (Real)
    input      [IN_WIDTH-1:0]       din_i, // Q (Imaginary)
    
    output reg [PHASE_WIDTH-1:0]    phase_out
);

    // Arctan table scaled for 16-bit phase (180 deg = 32768)
    reg [15:0] rot [0:15];
    initial begin
        rot[0]  = 16'h2000;    // 45.00 deg
        rot[1]  = 16'h12e4;    // 26.56 deg
        rot[2]  = 16'h09fb;    // 14.04 deg
        rot[3]  = 16'h0511;    // 7.13 deg
        rot[4]  = 16'h028b;    // 3.58 deg
        rot[5]  = 16'h0145;    // 1.79 deg
        rot[6]  = 16'h00a3;    // 0.90 deg
        rot[7]  = 16'h0051;    // 0.45 deg
        rot[8]  = 16'h0028;    // 0.22 deg
        rot[9]  = 16'h0014;    // 0.11 deg
        rot[10] = 16'h000a;    // 0.06 deg
        rot[11] = 16'h0005;    // 0.03 deg
        rot[12] = 16'h0003;    // 0.01 deg
        rot[13] = 16'h0002;
        rot[14] = 16'h0001;
        rot[15] = 16'h0000;
    end

    // Internal bit growth: Add 2 bits to prevent overflow during rotation gain (1.647)
    localparam INT_W = IN_WIDTH + 2;

    reg signed [INT_W-1:0]      x [0:STAGES];
    reg signed [INT_W-1:0]      y [0:STAGES];
    reg signed [PHASE_WIDTH-1:0] z [0:STAGES];

    // Stage 0: Pre-rotation to map vector to right-half plane (Q1 or Q4)
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            if ($signed(din_r) < 0) begin
                x[0] <= -$signed(din_r);
                y[0] <= -$signed(din_i);
                // Inverting the vector equals a 180-degree phase shift
                z[0] <= 16'h8000; 
            end else begin
                x[0] <= $signed(din_r);
                y[0] <= $signed(din_i);
                z[0] <= 16'h0000;
            end
        end
    end

    // Stages 1 to 16: CORDIC Vectoring iterations
    genvar i;
    generate
        for (i = 0; i < STAGES; i = i + 1) begin : cordic_stages
            always @(posedge sys_clk or negedge sys_nrst) begin
                if (!sys_nrst) begin
                    x[i+1] <= 0; y[i+1] <= 0; z[i+1] <= 0;
                end else if (sys_en) begin
                    // If Y is positive, rotate clockwise (subtract Y, add to Phase)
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

    // Output Mapping
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) phase_out <= 0;
        else if (sys_en) phase_out <= z[STAGES];
    end

endmodule