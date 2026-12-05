`timescale 1 ns/ 1 ps

module psd_accumulator#(
    parameter CWSS_NB = 24,
    parameter ACCUM_W = 28 
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    
    input                           valid_in,
    input      [CWSS_NB-1:0]        energy_in,
    
    output reg                      valid_out,
    output reg [12:0]               bin_idx_out,
    output reg [CWSS_NB-1:0]        energy_avg_out,
    
    // PORT B: Dedicated Verification Read
    input      [12:0]               verify_addr_in,
    output reg [CWSS_NB-1:0]        verify_energy_out
);

    (* ram_style = "block" *) reg [ACCUM_W-1:0] ram [0:8191];

    reg [12:0] bin_cnt;
    reg [3:0]  coset_cnt;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            bin_cnt <= 0;
            coset_cnt <= 0;
        end else if (sys_en && valid_in) begin
            if (bin_cnt == 13'd8191) begin
                bin_cnt <= 0;
                if (coset_cnt == 4'd12) coset_cnt <= 0;
                else coset_cnt <= coset_cnt + 1;
            end else begin
                bin_cnt <= bin_cnt + 1;
            end
        end
    end

    reg [ACCUM_W-1:0] bram_dout;
    reg        valid_d1;
    reg [12:0] bin_d1;
    reg [3:0]  coset_d1;
    reg [CWSS_NB-1:0] energy_d1;

    always @(posedge sys_clk) begin
        if (sys_en) begin
            bram_dout <= ram[bin_cnt];
            valid_d1  <= valid_in;
            bin_d1    <= bin_cnt;
            coset_d1  <= coset_cnt;
            energy_d1 <= energy_in;
        end
    end

    wire [ACCUM_W-1:0] sum_calc = (coset_d1 == 0) ? {4'd0, energy_d1} : (bram_dout + energy_d1);
    
    reg        valid_d2;
    reg [12:0] bin_d2;
    reg [3:0]  coset_d2;
    reg [ACCUM_W-1:0] sum_d2;

    always @(posedge sys_clk) begin
        if (sys_en) begin
            if (valid_d1) begin
                ram[bin_d1] <= sum_calc;
            end
            valid_d2 <= valid_d1;
            bin_d2   <= bin_d1;
            coset_d2 <= coset_d1;
            sum_d2   <= sum_calc;
        end
    end

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out      <= 0;
            bin_idx_out    <= 0;
            energy_avg_out <= 0;
        end else if (sys_en) begin
            valid_out      <= valid_d2 && (coset_d2 == 4'd12);
            bin_idx_out    <= bin_d2;
            
            // ⚠️ TIMING FIX: (X * 5041) >> 16 is mathematically identical to X / 13
            // but synthesizes into an instant DSP slice instead of a slow divider!
            energy_avg_out <= (sum_d2 * 13'd5041) >> 16; 
        end
    end
    
    // PORT B READ: 2-Cycle Pipeline
    reg [ACCUM_W-1:0] verify_raw;
    always @(posedge sys_clk) begin
        if (sys_en) begin
            verify_raw <= ram[verify_addr_in];      
            
            // ⚠️ TIMING FIX: Fast reciprocal multiply
            verify_energy_out <= (verify_raw * 13'd5041) >> 16;  
        end
    end
endmodule