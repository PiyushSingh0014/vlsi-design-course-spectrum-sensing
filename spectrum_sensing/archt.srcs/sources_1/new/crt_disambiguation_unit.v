`timescale 1 ns / 1 ps

module crt_disambiguation_unit #(
    parameter PHASE_RES = 16,
    parameter WIDEBAND_RES = 20 
)(
    input                           sys_clk,
    input                           sys_nrst, 
    input                           sys_en,
    input                           valid_in,
    input      [12:0]               bin_idx_in,
    input      [PHASE_RES-1:0]      phase_L1, 
    input      [PHASE_RES-1:0]      phase_L2, 
    input      [PHASE_RES-1:0]      phase_L3, 
    output reg                      crt_valid_out,
    output reg [12:0]               crt_bin_idx_out,
    output reg [WIDEBAND_RES-1:0]   wideband_freq_out
);

    wire [15:0] raw_phase = phase_L1; 
    
    reg [2:0] Z;
    always @(*) begin
        if      (raw_phase < 16'd5461)  Z = 3'd0;
        else if (raw_phase < 16'd16384) Z = 3'd1;
        else if (raw_phase < 16'd27306) Z = 3'd2;
        else if (raw_phase < 16'd38229) Z = 3'd3;
        else if (raw_phase < 16'd49152) Z = 3'd4;
        else if (raw_phase < 16'd60074) Z = 3'd5;
        else                            Z = 3'd0; 
    end

    wire [19:0] safe_Z = {17'd0, Z};
    wire [19:0] true_wideband_bin = (safe_Z * 20'd8192) + {7'd0, bin_idx_in};

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            crt_valid_out     <= 0;
            crt_bin_idx_out   <= 0;
            wideband_freq_out <= 0;
        end else if (sys_en) begin
            crt_valid_out     <= valid_in;
            crt_bin_idx_out   <= bin_idx_in;
            if (valid_in) begin
                wideband_freq_out <= true_wideband_bin;
            end
        end
    end
endmodule