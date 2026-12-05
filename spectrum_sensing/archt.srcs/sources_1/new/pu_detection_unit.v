`timescale 1 ns / 1 ps

module pu_detection_unit#(
    parameter PHASE_W       = 16,
    parameter MAG_THRESHOLD = 16'd5000,
    parameter [1:0] PFA_SEL = 2'd2      // 0: 0.1, 1: 0.05, 2: 0.01, 3: 0.001
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           valid_in,
    input      [12:0]               bin_idx_in,
    input      [15:0]               magnitude_in,
    input  signed [PHASE_W-1:0]     angle_in,

    output reg                      pu_valid_out,
    output reg [12:0]               fk_address_out,
    output reg [12:0]               bin_idx_out
);

    wire [12:0] bit_reversed_bin = {
        bin_idx_in[0], bin_idx_in[1], bin_idx_in[2], bin_idx_in[3],
        bin_idx_in[4], bin_idx_in[5], bin_idx_in[6], bin_idx_in[7],
        bin_idx_in[8], bin_idx_in[9], bin_idx_in[10], bin_idx_in[11], bin_idx_in[12]
    };

    wire [15:0] mag_sat   = (magnitude_in > 16'd16383) ? 16'd16383 : magnitude_in;
    wire [7:0]  rom_index = mag_sat[13:6];

    wire [15:0] adaptive_threshold;
    von_mises_rom #(.PFA_SEL(PFA_SEL)) vm_rom_inst (
        .sys_clk(sys_clk),
        .sys_en(sys_en),
        .index(rom_index),
        .threshold_out(adaptive_threshold)
    );

    reg [15:0] mag_d1;
    reg [12:0] bin_d1;
    reg [12:0] bit_rev_d1;
    reg        valid_d1;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            mag_d1     <= 16'd0; bin_d1   <= 13'd0;
            bit_rev_d1 <= 13'd0; valid_d1 <= 1'b0;
        end else if (sys_en) begin
            mag_d1     <= magnitude_in; bin_d1   <= bin_idx_in;
            bit_rev_d1 <= bit_reversed_bin; valid_d1 <= valid_in;
        end
    end

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            pu_valid_out   <= 1'b0;
            fk_address_out <= 13'd0;
            bin_idx_out    <= 13'd0;
        end else if (sys_en) begin
            if (valid_d1 && (mag_d1 > adaptive_threshold)) begin
                pu_valid_out   <= 1'b1;
                fk_address_out <= bit_rev_d1;
                bin_idx_out    <= bin_d1;
            end else begin
                pu_valid_out   <= 1'b0;
                fk_address_out <= 13'd0;
                bin_idx_out    <= 13'd0;
            end
        end
    end
endmodule