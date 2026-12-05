`timescale 1 ns / 1 ps

module cordic_rotation#(
    parameter DATA_W = 16,
    parameter PHASE_W = 16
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

    // 16-Stage Pipeline Registers
    reg signed [DATA_W-1:0]  x [0:16];
    reg signed [DATA_W-1:0]  y [0:16];
    reg signed [PHASE_W-1:0] z [0:16];
    reg [12:0]               bin_pipe [0:16];
    reg                      valid_pipe [0:16];

    // CORDIC Arctangent Table (Scaled to 16-bit Phase mapping)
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
    // STAGE 0: Quadrant Pre-Rotation (Handles +/- 180 degrees)
    // Target Magnitude = 1024. CORDIC Gain = 1.64676. Init Vector = 1024/1.646 = 622.
    // -------------------------------------------------------------------------
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_pipe[0] <= 0; bin_pipe[0] <= 0;
            x[0] <= 0; y[0] <= 0; z[0] <= 0;
        end else if (sys_en) begin
            valid_pipe[0] <= valid_in;
            bin_pipe[0]   <= bin_idx_in;
            
            // If angle > 90 deg (16384), rotate -90 deg
            if ($signed(phase_in) > 16384) begin
                x[0] <= 0; y[0] <= 622; z[0] <= $signed(phase_in) - 16384;
            end 
            // If angle < -90 deg (-16384), rotate +90 deg
            else if ($signed(phase_in) < -16384) begin
                x[0] <= 0; y[0] <= -622; z[0] <= $signed(phase_in) + 16384;
            end 
            // Else, no pre-rotation
            else begin
                x[0] <= 622; y[0] <= 0; z[0] <= phase_in;
            end
        end
    end

    // -------------------------------------------------------------------------
    // STAGES 1 to 16: Rotation Loop
    // -------------------------------------------------------------------------
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : cordic_stages
            always @(posedge sys_clk) begin
                if (sys_en) begin
                    valid_pipe[i+1] <= valid_pipe[i];
                    bin_pipe[i+1]   <= bin_pipe[i];
                    
                    // >>> performs Arithmetic Shift (keeps the sign bit safe)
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

    // Output Assignment
    assign valid_out    = valid_pipe[16];
    assign bin_idx_out  = bin_pipe[16];
    assign vector_x_out = x[16];
    assign vector_y_out = y[16];

endmodule