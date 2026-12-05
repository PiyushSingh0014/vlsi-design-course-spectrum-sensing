`timescale 1ns / 1ps

module tb_cwss_node_top;

    parameter N = 8192;
    parameter COSETS = 13;
    parameter TOTAL_SAMPLES = N * COSETS;
    
    reg clk; reg rst_n; reg en;
    reg [20:0] din_r; reg [20:0] din_i;
    
    
    wire valid_out; wire [12:0] bin_idx_out; wire [23:0] energy_avg_out;
    wire inst_valid_out; wire [15:0] inst_phase_out;
    wire diff_valid_out; wire [12:0] diff_bin_idx_out; wire [15:0] phase_diff_out;
    wire vec_valid_out; wire [12:0] vec_bin_idx_out; wire signed [15:0] vector_x_out; wire signed [15:0] vector_y_out;
    wire accum_valid_out; wire [12:0] accum_bin_idx_out; wire signed [15:0] accum_x_out; wire signed [15:0] accum_y_out;
    wire mag_valid_out; wire [12:0] mag_bin_idx_out; wire [15:0] magnitude_out; wire signed [15:0] angle_out;
    wire pu_valid_out; wire [12:0] fk_address_out;
    
    // FINAL SYSTEM OUTPUT WIRES
    wire final_pu_present;
    wire [12:0] final_fk_out;
    wire [23:0] final_psd_out;
    
    reg [15:0] input_mem [0:TOTAL_SAMPLES-1]; 
    integer final_file_out;
    integer i, coset, abs_idx;

    cwss_node_top dut (
        .sys_clk(clk), .sys_nrst(rst_n), .sys_en(en), .din_r(din_r), .din_i(din_i),
        .valid_out(valid_out), .bin_idx_out(bin_idx_out), .energy_avg_out(energy_avg_out),
        .inst_valid_out(inst_valid_out), .inst_phase_out(inst_phase_out),
        .diff_valid_out(diff_valid_out), .diff_bin_idx_out(diff_bin_idx_out), .phase_diff_out(phase_diff_out),
        .vec_valid_out(vec_valid_out), .vec_bin_idx_out(vec_bin_idx_out),
        .vector_x_out(vector_x_out), .vector_y_out(vector_y_out),
        .accum_valid_out(accum_valid_out), .accum_bin_idx_out(accum_bin_idx_out),
        .accum_x_out(accum_x_out), .accum_y_out(accum_y_out),
        .mag_valid_out(mag_valid_out), .mag_bin_idx_out(mag_bin_idx_out),
        .magnitude_out(magnitude_out), .angle_out(angle_out),
        .pu_valid_out(pu_valid_out), .fk_address_out(fk_address_out),
        
        .final_pu_present(final_pu_present),
        .final_fk_out(final_fk_out),
        .final_psd_out(final_psd_out)
    );

    always #5 clk = ~clk;

    initial begin
        clk = 0; rst_n = 0; en = 0; din_r = 0; din_i = 0;
        
        // UNIFIED FILENAME: Matches MATLAB exactly!
        $readmemh("D:/internship/codes/cwss_data.hex", input_mem);
        
        final_file_out = $fopen("D:/internship/codes/final_system_output.txt", "w");
        
        #200; rst_n = 1;
        #1000; en = 1;

        for (coset = 0; coset < COSETS; coset = coset + 1) begin
            $display("Streaming Coset %d...", coset);
            for (i = 0; i < N; i = i + 1) begin
                abs_idx = (coset * N) + i; 
                din_r = {{13{input_mem[abs_idx][15]}}, input_mem[abs_idx][15:8]};
                din_i = {{13{input_mem[abs_idx][7]}},  input_mem[abs_idx][7:0]};
                @(posedge clk);
            end
        end
        
        $display("All cosets streamed. Waiting for pipeline to flush...");
        din_r = 0; din_i = 0;
        repeat(20000) @(posedge clk); 
        
        $fclose(final_file_out);
        $display("Simulation Complete.");
        $stop;
    end

    // --- EXACT 5-CYCLE CAPTURE BLOCK ---
    reg mag_d1, mag_d2, mag_d3, mag_d4, mag_d5;
    always @(posedge clk) begin
        if (!rst_n) begin
            mag_d1 <= 0; mag_d2 <= 0; mag_d3 <= 0; mag_d4 <= 0; mag_d5 <= 0;
        end else begin
            mag_d1 <= dut.mag_valid_out; 
            mag_d2 <= mag_d1;
            mag_d3 <= mag_d2;
            mag_d4 <= mag_d3; 
            mag_d5 <= mag_d4;
        end
    end

    integer final_count = 0;
    always @(posedge clk) begin
        if (rst_n && mag_d5 && final_count < 8192) begin
            $fdisplay(final_file_out, "%d %d %d", final_pu_present, final_fk_out, final_psd_out);
            final_count = final_count + 1;
        end
    end
endmodule