`timescale 1 ns / 1 ps

module cwss_node_top#(
    parameter DATA_RES      = 8,
    parameter CWSS_NB       = 16,
    parameter PHASE_RES     = 16,
    parameter ACCUM_W       = 28,
    parameter MAG_THRESHOLD = 16'd5000,
    parameter PSD_THRESHOLD = 16'd100,
    parameter [1:0] PFA_SEL = 2'd2      // 0: 0.1, 1: 0.05, 2: 0.01, 3: 0.001
)(
    input                           sys_clk,
    input                           sys_nrst,
    input                           sys_en,
    input   [DATA_RES-1 : 0]        din_r,
    input   [DATA_RES-1 : 0]        din_i,

    output                          valid_out,
    output  [12:0]                  bin_idx_out,
    output  [CWSS_NB-1 : 0]         energy_avg_out,
    output                          inst_valid_out,
    output  [PHASE_RES-1 : 0]       inst_phase_out,
    output                          diff_valid_out,
    output  [12:0]                  diff_bin_idx_out,
    output  [PHASE_RES-1 : 0]       phase_diff_out,
    output                          vec_valid_out,
    output  [12:0]                  vec_bin_idx_out,
    output  signed [15:0]           vector_x_out,
    output  signed [15:0]           vector_y_out,
    output                          accum_valid_out,
    output  [12:0]                  accum_bin_idx_out,
    output  signed [15:0]           accum_x_out,
    output  signed [15:0]           accum_y_out,
    output                          mag_valid_out,
    output  [12:0]                  mag_bin_idx_out,
    output  [15:0]                  magnitude_out,
    output  signed [15:0]           angle_out,
    output                          pu_valid_out,
    output  [12:0]                  fk_address_out,

    output                          final_pu_present,
    output  [12:0]                  final_fk_out,
    output  [CWSS_NB-1:0]           final_psd_out,
    output  [19:0]                  final_wideband_fk_out,

    // Dynamic Coset Scaling Trigger
    output                          early_stop_out
);

    wire [CWSS_NB-1:0] internal_energy;
    wire [12:0]        verify_addr_wire;
    wire [CWSS_NB-1:0] verify_energy_wire;
    wire [12:0]        pu_aliased_bin_wire;

    cwss_frontend #( .DATA_RES(DATA_RES), .CWSS_NB(CWSS_NB), .PHASE_RES(PHASE_RES) ) frontend_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .din_r(din_r), .din_i(din_i),
        .out_ready(inst_valid_out), .energy_out(internal_energy), .phase_out(inst_phase_out)
    );

    psd_accumulator #( .CWSS_NB(CWSS_NB), .ACCUM_W(ACCUM_W) ) accum_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(inst_valid_out), .energy_in(internal_energy),
        .valid_out(valid_out), .bin_idx_out(bin_idx_out), .energy_avg_out(energy_avg_out),
        .verify_addr_in(verify_addr_wire),
        .verify_energy_out(verify_energy_wire)
    );

    wire [PHASE_RES-1:0] phase_diff_L1, phase_diff_L2, phase_diff_L3;

    wire vec_valid_L1, vec_valid_L2, vec_valid_L3;
    wire signed [15:0] vec_x_L1, vec_y_L1;
    wire signed [15:0] vec_x_L2, vec_y_L2;
    wire signed [15:0] vec_x_L3, vec_y_L3;
    wire [12:0] internal_vec_bin_idx;

    assign phase_diff_out  = phase_diff_L1;
    assign vector_x_out    = vec_x_L1;
    assign vector_y_out    = vec_y_L1;
    assign vec_valid_out   = vec_valid_L1;
    assign vec_bin_idx_out = internal_vec_bin_idx;

    phase_diff_engine #( .PHASE_RES(PHASE_RES) ) diff_engine_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(inst_valid_out), .phase_in(inst_phase_out),
        .valid_out(diff_valid_out), .bin_idx_out(diff_bin_idx_out),
        .phase_diff_L1(phase_diff_L1),
        .phase_diff_L2(phase_diff_L2),
        .phase_diff_L3(phase_diff_L3)
    );

    wire        crt_valid_wire;
    wire [12:0] crt_bin_idx_wire;
    wire [19:0] crt_wideband_freq_wire;

    crt_disambiguation_unit #( .PHASE_RES(PHASE_RES), .WIDEBAND_RES(20) ) crt_engine_inst (
        .sys_clk(sys_clk),
        .sys_nrst(sys_nrst),
        .sys_en(sys_en),
        .valid_in(diff_valid_out), .bin_idx_in(diff_bin_idx_out),
        .phase_L1(phase_diff_L1), .phase_L2(phase_diff_L2), .phase_L3(phase_diff_L3),
        .crt_valid_out(crt_valid_wire), .crt_bin_idx_out(crt_bin_idx_wire),
        .wideband_freq_out(crt_wideband_freq_wire)
    );

    // =========================================================================
    // DETERMINISTIC FRAME 5 SNAPSHOT
    // =========================================================================
    reg [19:0] crt_memory_buffer [0:8191];

    integer crt_i;
    initial begin
        for (crt_i = 0; crt_i < 8192; crt_i = crt_i + 1) begin
            crt_memory_buffer[crt_i] = 20'd0;
        end
    end

    reg [4:0] frame_counter;
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            frame_counter <= 5'd0;
        end else if (sys_en && diff_valid_out && diff_bin_idx_out == 13'd8191) begin
            if (frame_counter < 5'd31) frame_counter <= frame_counter + 5'd1;
        end
    end

    wire crt_capture_window = (frame_counter == 5'd5);

    always @(posedge sys_clk) begin
        if (sys_en && crt_valid_wire && crt_capture_window) begin
            crt_memory_buffer[crt_bin_idx_wire] <= crt_wideband_freq_wire;
        end
    end

    assign final_wideband_fk_out = crt_memory_buffer[final_fk_out];

    // =========================================================================
    // DYNAMIC COSET SCALING (POWER SAVING NOVELTY)
    // =========================================================================
    reg early_stop_reg;
    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            early_stop_reg <= 1'b0;
        end else if (sys_en && inst_valid_out && (internal_energy > 16'd1000) && (frame_counter > 5'd5)) begin
            early_stop_reg <= 1'b1;
        end
    end
    assign early_stop_out = early_stop_reg;

    // =========================================================================
    // CORDIC ROTATION & NON-COHERENT MULTI-LAG ACCUMULATION PATH
    // =========================================================================
    cordic_rotation #( .DATA_W(16), .PHASE_W(16) ) cordic_L1 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(diff_valid_out), .bin_idx_in(diff_bin_idx_out), .phase_in(phase_diff_L1),
        .valid_out(vec_valid_L1), .bin_idx_out(internal_vec_bin_idx),
        .vector_x_out(vec_x_L1), .vector_y_out(vec_y_L1)
    );

    cordic_rotation #( .DATA_W(16), .PHASE_W(16) ) cordic_L2 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(diff_valid_out), .bin_idx_in(diff_bin_idx_out), .phase_in(phase_diff_L2),
        .valid_out(vec_valid_L2), .bin_idx_out(),
        .vector_x_out(vec_x_L2), .vector_y_out(vec_y_L2)
    );

    cordic_rotation #( .DATA_W(16), .PHASE_W(16) ) cordic_L3 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(diff_valid_out), .bin_idx_in(diff_bin_idx_out), .phase_in(phase_diff_L3),
        .valid_out(vec_valid_L3), .bin_idx_out(),
        .vector_x_out(vec_x_L3), .vector_y_out(vec_y_L3)
    );

    wire signed [15:0] accum_x_L1, accum_y_L1;
    wire signed [15:0] accum_x_L2, accum_y_L2;
    wire signed [15:0] accum_x_L3, accum_y_L3;

    vector_accumulator #( .DATA_W(16), .ACCUM_W(16) ) accum_vec_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(vec_valid_L1), .bin_idx_in(internal_vec_bin_idx),
        .x_in_L1(vec_x_L1), .y_in_L1(vec_y_L1),
        .x_in_L2(vec_x_L2), .y_in_L2(vec_y_L2),
        .x_in_L3(vec_x_L3), .y_in_L3(vec_y_L3),
        .valid_out(accum_valid_out), .bin_idx_out(accum_bin_idx_out),
        .x_accum_L1(accum_x_L1), .y_accum_L1(accum_y_L1),
        .x_accum_L2(accum_x_L2), .y_accum_L2(accum_y_L2),
        .x_accum_L3(accum_x_L3), .y_accum_L3(accum_y_L3)
    );

    assign accum_x_out = accum_x_L1;
    assign accum_y_out = accum_y_L1;

    // Parallel Vectoring CORDICs: compute |V_L1|, |V_L2|, |V_L3| unshifted
    wire               mag_valid_L1, mag_valid_L2, mag_valid_L3;
    wire [12:0]        mag_bin_L1;
    wire [15:0]        mag_L1, mag_L2, mag_L3;
    wire signed [15:0] angle_L1;

    cordic_vectoring_two #( .DATA_W(16), .PHASE_W(16) ) cordic3_L1 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(accum_valid_out), .bin_idx_in(accum_bin_idx_out),
        .x_in(accum_x_L1), .y_in(accum_y_L1),
        .valid_out(mag_valid_L1), .bin_idx_out(mag_bin_L1),
        .magnitude_out(mag_L1), .angle_out(angle_L1)
    );

    cordic_vectoring_two #( .DATA_W(16), .PHASE_W(16) ) cordic3_L2 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(accum_valid_out), .bin_idx_in(accum_bin_idx_out),
        .x_in(accum_x_L2), .y_in(accum_y_L2),
        .valid_out(mag_valid_L2), .bin_idx_out(),
        .magnitude_out(mag_L2), .angle_out()
    );

    cordic_vectoring_two #( .DATA_W(16), .PHASE_W(16) ) cordic3_L3 (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(accum_valid_out), .bin_idx_in(accum_bin_idx_out),
        .x_in(accum_x_L3), .y_in(accum_y_L3),
        .valid_out(mag_valid_L3), .bin_idx_out(),
        .magnitude_out(mag_L3), .angle_out()
    );

    // Non-coherent combination: |V_L1| + |V_L2| + |V_L3| (max ~55,662 -> unsigned 16-bit)
    wire [17:0] mag_sum_18b = {2'b00, mag_L1} + {2'b00, mag_L2} + {2'b00, mag_L3};

    reg               mag_comb_valid;
    reg [12:0]        mag_comb_bin;
    reg [15:0]        mag_comb_out;
    reg signed [15:0] angle_comb_out;

    always @(posedge sys_clk or negedge sys_nrst) begin
        if (!sys_nrst) begin
            mag_comb_valid <= 1'b0;
            mag_comb_bin   <= 13'd0;
            mag_comb_out   <= 16'd0;
            angle_comb_out <= 16'sd0;
        end else if (sys_en) begin
            mag_comb_valid <= mag_valid_L1;
            mag_comb_bin   <= mag_bin_L1;
            mag_comb_out   <= (mag_sum_18b > 18'd65535) ? 16'hFFFF : mag_sum_18b[15:0];
            angle_comb_out <= angle_L1;
        end
    end

    assign mag_valid_out   = mag_comb_valid;
    assign mag_bin_idx_out = mag_comb_bin;
    assign magnitude_out   = mag_comb_out;
    assign angle_out       = angle_comb_out;

    // =========================================================================
    // PU DETECTION & FINAL PSD VERIFICATION
    // =========================================================================
    pu_detection_unit #(
        .PHASE_W(16),
        .MAG_THRESHOLD(MAG_THRESHOLD),
        .PFA_SEL(PFA_SEL)
    ) pu_detect_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .valid_in(mag_comb_valid), .bin_idx_in(mag_comb_bin),
        .magnitude_in(mag_comb_out), .angle_in(angle_comb_out),
        .pu_valid_out(pu_valid_out), .fk_address_out(fk_address_out),
        .bin_idx_out(pu_aliased_bin_wire)
    );

    final_decision_unit #( .PSD_THRESHOLD(PSD_THRESHOLD), .CWSS_NB(CWSS_NB) ) final_decision_inst (
        .sys_clk(sys_clk), .sys_nrst(sys_nrst), .sys_en(sys_en),
        .pu_valid_in(pu_valid_out),
        .fk_address_in(fk_address_out),
        .bin_idx_in(pu_aliased_bin_wire),
        .psd_read_addr_out(verify_addr_wire),
        .psd_energy_in(verify_energy_wire),
        .final_pu_present(final_pu_present),
        .final_fk_out(final_fk_out),
        .final_psd_out(final_psd_out)
    );

endmodule