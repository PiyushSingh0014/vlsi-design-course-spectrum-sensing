`timescale 1 ns / 1 ps

module cordic_vectoring_two#(
    parameter DATA_W = 16,
    parameter PHASE_W = 16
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
    output reg [DATA_W-1:0]         magnitude_out, // Unsigned magnitude
    output reg signed [PHASE_W-1:0] angle_out      // Final phase angle
);

    // 16-Stage Pipeline Registers
    reg signed [DATA_W-1:0]  x [0:16];
    reg signed [DATA_W-1:0]  y [0:16];
    reg signed [PHASE_W-1:0] z [0:16];
    reg [12:0]               bin_pipe [0:16];
    reg                      valid_pipe [0:16];

    // CORDIC Arctangent Table (Scaled for 16-bit phase)
    function [15:0] get_atan;
        input [3:0] index;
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

    // -------------------------------------------------------------------------
    // STAGE 0: Pre-rotation to force the vector into Quadrants 1 or 4 (+X)
    // -------------------------------------------------------------------------
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_pipe[0] <= 0; bin_pipe[0] <= 0;
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            valid_pipe[0] <= valid_in;
            bin_pipe[0]   <= bin_idx_in;
            
            // If vector is in Q2 or Q3 (Negative X), rotate it by 90 or -90 to force it to +X
            if (x_in < 0) begin
                if (y_in >= 0) begin // Q2
                    x[0] <= y_in; y[0] <= -x_in; z[0] <= 16384; 
                end else begin       // Q3
                    x[0] <= -y_in; y[0] <= x_in; z[0] <= -16384; 
                end
            end else begin           // Q1 or Q4 (Already +X)
                x[0] <= x_in; y[0] <= y_in; z[0] <= 0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // STAGES 1 to 16: Vectoring Mode (Drive Y to 0)
    // -------------------------------------------------------------------------
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : cordic_vectoring_stages
            always @(posedge sys_clk) begin
                if (sys_en) begin
                    valid_pipe[i+1] <= valid_pipe[i];
                    bin_pipe[i+1]   <= bin_pipe[i];
                    
                    // If Y is positive, rotate negatively (down). 
                    // If Y is negative, rotate positively (up).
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

    // -------------------------------------------------------------------------
    // FINAL OUTPUT
    // -------------------------------------------------------------------------
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out     <= 0;
            bin_idx_out   <= 0;
            magnitude_out <= 0;
            angle_out     <= 0;
        end else if (sys_en) begin
            valid_out   <= valid_pipe[16];
            bin_idx_out <= bin_pipe[16];
            
            // X contains the final Magnitude (Scaled by CORDIC gain 1.6467)
            // We ensure it is cast to a positive number
            if (x[16] > 0) magnitude_out <= x[16];
            else           magnitude_out <= 0;
            
            angle_out <= z[16];
        end
    end

endmodule