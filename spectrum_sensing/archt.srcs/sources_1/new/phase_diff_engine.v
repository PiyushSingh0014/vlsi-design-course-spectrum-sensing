`timescale 1 ns / 1 ps

module phase_diff_engine#(
    parameter PHASE_RES = 16
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,

    input                           valid_in,
    input      [PHASE_RES-1:0]      phase_in,

    output reg                      valid_out,
    output reg [12:0]               bin_idx_out,
    
    // NOVELTY: Multi-Lag Parallel Outputs
    output reg [PHASE_RES-1:0]      phase_diff_L1, // (t) - (t-1)
    output reg [PHASE_RES-1:0]      phase_diff_L2, // (t) - (t-2)
    output reg [PHASE_RES-1:0]      phase_diff_L3  // (t) - (t-3)
);

    // --- A. TAPPED DELAY LINE (3 BRAMs) ---
    // Forces Vivado to infer True BRAM. Uses 0 DSPs!
    (* ram_style = "block" *) reg [PHASE_RES-1:0] ram_L1 [0:8191];
    (* ram_style = "block" *) reg [PHASE_RES-1:0] ram_L2 [0:8191];
    (* ram_style = "block" *) reg [PHASE_RES-1:0] ram_L3 [0:8191];

    integer i;
    initial begin
        for (i = 0; i < 8192; i = i + 1) begin
            ram_L1[i] = 0; ram_L2[i] = 0; ram_L3[i] = 0;
        end
    end

    reg [12:0] bin_cnt = 0;
    reg [3:0]  coset_cnt = 0;
    
    reg [PHASE_RES-1:0] phase_in_d1 = 0;
    reg                 valid_in_d1 = 0;
    reg [12:0]          bin_d1 = 0;
    
    reg [PHASE_RES-1:0] prev_L1 = 0;
    reg [PHASE_RES-1:0] prev_L2 = 0;
    reg [PHASE_RES-1:0] prev_L3 = 0;

    always @(posedge sys_clk) begin
        if (sys_en) begin
            // 1. Counter Logic
            if (valid_in) begin
                bin_cnt <= (bin_cnt == 13'd8191) ? 0 : bin_cnt + 1;
                if (bin_cnt == 13'd8191) begin
                    coset_cnt <= (coset_cnt == 4'd12) ? 0 : coset_cnt + 1;
                end
            end
            
            // 2. Read Stage (Read all 3 Lags in parallel)
            if (valid_in) begin
                prev_L1 <= ram_L1[bin_cnt];
                prev_L2 <= ram_L2[bin_cnt];
                prev_L3 <= ram_L3[bin_cnt];
            end
            
            // 3. Pipeline Alignment
            valid_in_d1 <= valid_in;
            phase_in_d1 <= phase_in;
            bin_d1      <= bin_cnt;
            
            // 4. Write Stage (The Cascade Shift)
            if (valid_in_d1) begin
                ram_L1[bin_d1] <= phase_in_d1;
                ram_L2[bin_d1] <= prev_L1; // Push t-1 to t-2
                ram_L3[bin_d1] <= prev_L2; // Push t-2 to t-3
            end
        end
    end

    // --- B. OUTPUT MATH STAGE ---
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            valid_out <= 0; bin_idx_out <= 0;
            phase_diff_L1 <= 0; phase_diff_L2 <= 0; phase_diff_L3 <= 0;
        end else if (sys_en) begin
            valid_out   <= valid_in_d1;
            bin_idx_out <= bin_d1;
            
            // Parallel wrap-around math
            phase_diff_L1 <= $signed(phase_in_d1) - $signed(prev_L1);
            phase_diff_L2 <= $signed(phase_in_d1) - $signed(prev_L2);
            phase_diff_L3 <= $signed(phase_in_d1) - $signed(prev_L3);
        end
    end
endmodule